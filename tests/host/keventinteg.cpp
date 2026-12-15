// SPDX-License-Identifier: GPL-3.0-or-later

// Bounded host integration scenario for the real kernel/kevent.cpp (not the header-level
// counter helpers): a plain kqueue with EVFILT_USER NOTE_TRIGGER and EVFILT_MACHPORT
// readiness, then workloop_collect() on a workloop with no deliverable event. It proves
// event-source attribution (user / mach-port) and the empty-return rescan through the
// production activate/apply/collect/produce/workloop_collect paths, and prints the exact
// aggregate report.
//
// Darwin host build (tests/host/kevent_shims supplies only the OS primitives; the kernel
// services are test doubles below):
//   c++ -std=gnu++20 -O2 -Wno-unused-parameter -D_XOPEN_SOURCE=700 \
//     -include tests/host/kevent_shims/kevent_compat.h -Itests/host/kevent_shims -Ikernel \
//     tests/host/keventinteg.cpp kernel/kevent.cpp -o build/host/keventinteg -pthread
//
// Limitation: ipc::watch_main() needs the shared IPC arena and is not part of this
// link; its accounting call site is compile-covered and helper-tested by keventtest.cpp.
#include <fcntl.h>
#include <pthread.h>
#include <sys/types.h>
#include <unistd.h>

#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstring>

#include "../../kernel/commpage.h"
#include "../../kernel/ipc.h"
#include "../../kernel/kevent.h"
#include "../../kernel/proc.h"
#include "../../kernel/shm.h"
#include "../../kernel/signals.h"
#include "../../kernel/threads.h"
#include "../../kernel/trap.h"

// ---- kernel-service test doubles (the scenario drives only kevent.cpp) -----------------

namespace idroid {

uint32_t g_log_mask = 0;

void logf(const char*, ...) {}

namespace commpage {
uint64_t absolute_time() { return 0; }
}  // namespace commpage

namespace shm {
bool wait(std::atomic<uint32_t>*, uint32_t, int64_t, bool*) { return true; }
}  // namespace shm

namespace proc {
int32_t self_pid() { return 1; }
std::atomic<uint32_t>* events_word() { return nullptr; }
bool event_state(int32_t, uint32_t*, uint32_t*, bool*, int32_t*) { return false; }
bool poll_children() { return false; }
}  // namespace proc

namespace threads {
void workloop_request(uint64_t, int32_t) {}
void kevent_request(bool) {}
}  // namespace threads

ThreadHost* current_thread() { return nullptr; }
int create_host_thread(pthread_t*, const pthread_attr_t*, void* (*)(void*), void*) { return 0; }

namespace ipc {
ReadyHook g_test_hook = nullptr;
uint64_t g_test_cookie = 0;

void set_ready_hook(uint32_t, ReadyHook hook, uint64_t cookie) {
  g_test_hook = hook;
  g_test_cookie = cookie;
}
void set_ready_batch_hook(ReadyBatchHook) {}
void clear_ready_hook(uint32_t, uint64_t) { g_test_hook = nullptr; }
bool peek(uint32_t, uint32_t* size, uint32_t* member) {
  if (size) *size = 64;
  if (member) *member = 0x456;
  return true;
}
uint64_t receive_into(uint32_t, uint64_t, uint64_t, uint32_t, uint32_t* out_size,
                      uint32_t*, bool*) {
  if (out_size) *out_size = 0;
  return 0;
}
}  // namespace ipc

namespace trap {
void necp_route_event() {}
bool necp_has_route_watch() { return false; }
void necp_route_tick() {}
}  // namespace trap

namespace darwin {
int err(int value) { return value; }
}  // namespace darwin

}  // namespace idroid

pid_t gettid() { return getpid(); }

// OS primitives: only the shapes kernel/kevent.cpp needs. The exercised paths do not
// depend on host epoll/eventfd wakeups (the helper threads are not started).
extern "C" int epoll_create1(int) { return -1; }
extern "C" int epoll_ctl(int, int, int, struct epoll_event*) { return -1; }
extern "C" int epoll_wait(int, struct epoll_event*, int, int) { return -1; }
extern "C" int eventfd(unsigned int, int) { return open("/dev/null", O_RDWR | O_CLOEXEC); }

// ---- scenario -------------------------------------------------------------------------

using namespace idroid;
using namespace idroid::kevent;

namespace {

int g_failures = 0;

void check(bool ok, const char* what) {
  printf("%s: %s\n", ok ? "ok" : "FAILED", what);
  if (!ok) ++g_failures;
}

bool has(const char* text, const char* needle) { return strstr(text, needle) != nullptr; }

uint64_t val(const std::atomic<uint64_t>& v) { return v.load(std::memory_order_relaxed); }

constexpr int16_t kFilterUser = -10, kFilterMachPort = -8;
constexpr uint16_t kEvAdd = 0x1;
constexpr uint32_t kNoteTrigger = 0x01000000;

struct QosKev {  // Darwin's kevent_qos_s, the layout kevent.cpp copies
  uint64_t ident;
  int16_t filter;
  uint16_t flags;
  int32_t qos;
  uint64_t udata;
  uint32_t fflags;
  uint32_t xflags;
  int64_t data;
  uint64_t ext[4];
};
static_assert(sizeof(QosKev) == 72);

// kevent(kq, changelist, nchanges, eventlist, nevents, data_out, data_available, flags),
// the qos form (which 374) the guest uses.
trap::Sys call_kevent(trap::Ctx& ctx, int fd, QosKev* changes, int nchanges, QosKev* events,
                      int nevents) {
  uint64_t a[8] = {static_cast<uint64_t>(fd), reinterpret_cast<uint64_t>(changes),
                   static_cast<uint64_t>(nchanges), reinterpret_cast<uint64_t>(events),
                   static_cast<uint64_t>(nevents), 0, 0, 0};
  return kevent::kevent(ctx, 374, a);
}

void run() {
  diag_enable();
  trap::Ctx ctx{};

  // 1. A user event: apply() -> activate(kUser) -> collect()/produce().
  trap::Sys r = kevent::kqueue_create();
  check(r.err == 0 && r.v0 >= 0, "kqueue_create");
  int kq = static_cast<int>(r.v0);
  QosKev user{};
  user.ident = 0x111;
  user.filter = kFilterUser;
  user.flags = kEvAdd;
  user.fflags = kNoteTrigger;
  QosKev events[4] = {};
  r = call_kevent(ctx, kq, &user, 1, events, 4);
  check(r.err == 0 && r.v0 == 1, "NOTE_TRIGGER delivers one user event");
  check(events[0].filter == kFilterUser && events[0].ident == 0x111,
        "the delivered event is the user knote");

  // 2. A mach-port readiness: apply() registers the production port_ready() hook; calling
  //    it is what the IPC watcher does, then collect() produces the event.
  r = kevent::kqueue_create();
  check(r.err == 0 && r.v0 >= 0, "second kqueue_create");
  int kq2 = static_cast<int>(r.v0);
  QosKev port{};
  port.ident = 0x123;
  port.filter = kFilterMachPort;
  port.flags = kEvAdd;
  r = call_kevent(ctx, kq2, &port, 1, nullptr, 0);
  check(r.err == 0 && idroid::ipc::g_test_hook != nullptr, "mach-port registration installs the hook");
  if (idroid::ipc::g_test_hook) idroid::ipc::g_test_hook(idroid::ipc::g_test_cookie);
  QosKev port_events[2] = {};
  r = call_kevent(ctx, kq2, nullptr, 0, port_events, 2);
  check(r.err == 0 && r.v0 == 1, "port_ready activation delivers one mach-port event");
  check(port_events[0].filter == kFilterMachPort && port_events[0].ident == 0x123,
        "the delivered event is the mach-port knote");

  // 3. Workloop empty returns: add one inactive user knote through a change batch, then
  //    collect twice with nothing to deliver. The production empty-return path rescans
  //    the knotes each time.
  uint8_t list_buf[8 + 72 * 16] = {};
  uint64_t list = reinterpret_cast<uint64_t>(list_buf + 8);  // kqueue_id_t goes before it
  uint8_t data_buf[1024] = {};
  uint64_t left = 0;
  QosKev wl_change{};
  wl_change.ident = 0x222;
  wl_change.filter = kFilterUser;
  wl_change.flags = kEvAdd;
  int n = kevent::workloop_collect(0xabc, reinterpret_cast<uint64_t>(&wl_change), 1, list,
                                   reinterpret_cast<uint64_t>(data_buf), sizeof data_buf, &left,
                                   false, 0x99);
  check(n == 0, "workloop with an inactive knote returns no event");
  n = kevent::workloop_collect(0xabc, 0, 0, list, reinterpret_cast<uint64_t>(data_buf),
                               sizeof data_buf, &left, false, 0x99);
  check(n == 0, "empty workloop return");
  check(val(g_diag.wl_empty) == 2 && val(g_diag.wl_rescans) == 2 &&
            val(g_diag.wl_rescan_scans) == 2,
        "production empty-return rescan counted twice, one knote each");

  // 4. The report attributes the events to their sources and shows the rescan work.
  static char report[32768];
  size_t len = diag_format(report, sizeof report);
  check(len > 0 && len < sizeof report, "aggregate report formatted");
  check(has(report, "kqdiag source other=0 port=1 epoll=0 timer=0 proc=0 user=1 workloop=0"),
        "source attribution: one user, one mach-port");
  check(has(report, "kqdiag filter -10 user act=1 prod=1 del=1"),
        "filter -10 user produced and delivered one");
  check(has(report, "kqdiag filter -8 machport act=1 prod=1 del=1"),
        "filter -8 machport produced and delivered one");
  check(has(report, "kqdiag workloop calls=2 returning=0 changes=1 events=0 empty=2 errors=0 "
                    "rescans=2 rescan_knotes=2"),
        "workloop return/changes/empty/rescan aggregates");
  check(has(report, "kqdiag workloop_return 0:2"), "empty-return histogram");
  check(has(report, "kqdiag workloop_changes 0:1 1:1"), "nchanges histogram");
  check(has(report, "wl=0xabc") && has(report, "rescan_scans=2"),
        "per-kq workloop attribution");

  printf("--- kqdiag report ---\n%s--- end report ---\n", report);
}

}  // namespace

int main() {
  run();
  if (g_failures)
    printf("%d FAILED\n", g_failures);
  else
    printf("done\n");
  return g_failures ? 1 : 0;
}
