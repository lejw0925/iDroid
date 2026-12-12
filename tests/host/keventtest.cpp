// SPDX-License-Identifier: GPL-3.0-or-later

// Host test of the opt-in kqueue/kevent aggregate diagnostics (kernel/kevent.h). The
// counters are header-only on purpose: this test exercises the same record and format
// functions the kernel calls, without linking kevent.cpp's kernel dependencies.
//   c++ -std=gnu++20 -O2 -D_XOPEN_SOURCE=700 -Ikernel tests/host/keventtest.cpp -o build/host/keventtest
//   (on Android arm64: the NDK clang++ with --target=aarch64-linux-android33 -static)
// scripts/test-host.sh does not build it yet (outside this mission's file scope).
#include <sys/wait.h>
#include <unistd.h>

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>

#include "../../kernel/kevent.h"

using namespace idroid::kevent;

namespace {

int g_failures = 0;

void check(bool ok, const char* what) {
  if (!ok) {
    ++g_failures;
    printf("FAILED: %s\n", what);
  } else {
    printf("ok: %s\n", what);
  }
}

uint64_t val(const std::atomic<uint64_t>& v) { return v.load(std::memory_order_relaxed); }

uint32_t val(const std::atomic<uint32_t>& v) { return v.load(std::memory_order_relaxed); }

bool has(const char* text, const char* needle) { return strstr(text, needle) != nullptr; }

// Enabled reports from the production record functions.
void accounting() {
  diag_enable();
  check(diag_on(), "diag_enable turns the flag on");

  diag_note_activate(-8, 3, DiagSource::kPort);
  diag_note_activate(-8, 3, DiagSource::kPort);
  diag_note_activate(-7, 3, DiagSource::kTimer);
  diag_note_activate(-10, 3, DiagSource::kUser);
  diag_note_activate(-17, 5, DiagSource::kWorkloop);

  check(val(g_diag.sources[static_cast<int>(DiagSource::kPort)]) == 2, "source port counts 2");
  check(val(g_diag.sources[static_cast<int>(DiagSource::kTimer)]) == 1, "source timer counts 1");
  check(val(g_diag.sources[static_cast<int>(DiagSource::kUser)]) == 1, "source user counts 1");
  check(val(g_diag.sources[static_cast<int>(DiagSource::kWorkloop)]) == 1, "source workloop counts 1");

  check(val(g_diag.filters[8].activations) == 2, "filter -8 (machport) activations 2");
  check(val(g_diag.filters[7].activations) == 1, "filter -7 (timer) activations 1");
  check(val(g_diag.filters[10].activations) == 1, "filter -10 (user) activations 1");
  check(val(g_diag.filters[17].activations) == 1, "filter -17 (workloop) activations 1");
  check(val(g_diag.kqs[3].activations) == 4, "kq 3 counts its four activations");
  check(val(g_diag.kqs[5].activations) == 1, "kq 5 counts its workloop activation");

  diag_note_produce(-8, 3);
  diag_note_produce(-8, 3);
  diag_note_produce(-7, 3);
  diag_note_delivered(-8, 3);
  diag_note_delivered(-8, 3);
  diag_note_delivered(-7, 3);
  check(val(g_diag.filters[8].produced) == 2 && val(g_diag.filters[8].delivered) == 2,
        "machport produced/delivered 2");
  check(val(g_diag.filters[7].produced) == 1 && val(g_diag.filters[7].delivered) == 1,
        "timer produced/delivered 1");
  check(val(g_diag.kqs[3].produced) == 3 && val(g_diag.kqs[3].delivered) == 3,
        "kq 3 produced/delivered 3");

  // A workloop collect that returned 0 and rescanned its knotes, then a return with two
  // events and two changes.
  diag_note_wl_id(5, 0xabc);
  diag_note_wl_collect(5, 0, 0, 0, 0, true);
  diag_note_wl_rescan(5, 6);
  diag_note_wl_collect(5, 2, 2, 2, 0, false);
  diag_note_wl_collect(5, 1, 3, 2, 1, false);
  check(val(g_diag.wl_collects) == 3, "workloop calls 3");
  check(val(g_diag.wl_returning) == 1, "workloop returning 1");
  check(val(g_diag.wl_changes) == 3, "workloop changes sum 3");
  check(val(g_diag.wl_events) == 4, "workloop events sum 4");
  check(val(g_diag.wl_errors) == 1, "workloop errors sum 1");
  check(val(g_diag.wl_empty) == 1, "workloop empty returns 1");
  check(val(g_diag.wl_rescans) == 1 && val(g_diag.wl_rescan_scans) == 6,
        "workloop empty-return rescan counted");
  check(val(g_diag.wl_return_hist[0]) == 1 && val(g_diag.wl_return_hist[2]) == 1 &&
            val(g_diag.wl_return_hist[3]) == 1,
        "workloop return histogram");
  check(val(g_diag.wl_changes_hist[0]) == 1 && val(g_diag.wl_changes_hist[2]) == 1 &&
            val(g_diag.wl_changes_hist[1]) == 1,
        "workloop nchanges histogram");
  check(val(g_diag.kqs[5].wl_id) == 0xabc, "per-kq workloop id");
  check(val(g_diag.kqs[5].changes) == 3, "per-kq change sum");
  check(val(g_diag.kqs[5].empty) == 1, "per-kq empty return");
  check(val(g_diag.kqs[5].rescans) == 1 && val(g_diag.kqs[5].rescan_scans) == 6,
        "per-kq rescan work");

  diag_note_collect(3, 7, 3);
  diag_note_collect(5, 2, 0);
  diag_note_collect_wait(5);
  diag_note_find(3, 4);
  diag_note_wl_owner_scan(5, 3);
  check(val(g_diag.collect_calls) == 2 && val(g_diag.collect_events) == 3,
        "collect calls/events");
  check(val(g_diag.collect_scans) == 9, "collect knote scans sum 9");
  check(val(g_diag.collect_finds) == 4, "find scans 4");
  check(val(g_diag.wl_owner_scans) == 3, "workloop owner scans 3");
  check(val(g_diag.kqs[3].collects) == 1 && val(g_diag.kqs[3].scan_knotes) == 7,
        "per-kq collect scan work");
  check(val(g_diag.kqs[5].waits) == 1, "per-kq collect wait");

  // IPC watcher: one 3-port batch, one overflow-only pass that scanned 500 ports.
  diag_note_watch(3, 0, 0, false);
  diag_note_watch(0, 1, 500, true);
  check(val(g_diag.watch_passes) == 2 && val(g_diag.watch_batches) == 1,
        "watcher passes/batches");
  check(val(g_diag.watch_ports) == 3 && val(g_diag.watch_max_batch) == 3, "watcher ports/max");
  check(val(g_diag.watch_hist[3]) == 1 && val(g_diag.watch_hist[0]) == 1,
        "watcher batch histogram");
  check(val(g_diag.watch_overflow_passes) == 1 && val(g_diag.watch_overflow_ports) == 500,
        "watcher overflow scan");
  check(val(g_diag.watch_hook_calls) == 4, "watcher hook calls (3 rings + 1 overflow)");

  diag_note_wl_request();
  diag_note_wl_request();
  diag_note_kevent_request(false);
  diag_note_kevent_request(true);
  check(val(g_diag.wl_requests) == 2, "workloop requests 2");
  check(val(g_diag.kevent_requests) == 2 && val(g_diag.manager_requests) == 1,
        "kevent/manager requests");
}

// Stable aggregate text: the lines the reporter writes, checked for the same counts.
void formatting() {
  static char buf[32768];
  size_t n = diag_format(buf, sizeof buf);
  check(n > 0 && n < sizeof buf && buf[n] == 0, "format returns a NUL-terminated length");
  check(has(buf, "kqdiag enabled filters=32 kqs=4096 sources=7"), "format header");
  check(has(buf, "kqdiag source other=0 port=2 epoll=0 timer=1 proc=0 user=1 workloop=1"),
        "format sources");
  check(has(buf, "kqdiag watch passes=2 batches=1 ports=3 max_batch=3 overflow_passes=1 "
                  "overflow_ports=500 hook_calls=4"),
        "format watcher aggregates");
  check(has(buf, "kqdiag watch_batch 0:1 1:0 2:0 3:1"), "format watcher histogram");
  check(has(buf, "kqdiag workloop calls=3 returning=1 changes=3 events=4 empty=1 errors=1 "
                  "rescans=1 rescan_knotes=6"),
        "format workloop aggregates");
  check(has(buf, "kqdiag workloop_return 0:1 1:0 2:1 3:1"), "format return histogram");
  check(has(buf, "kqdiag workloop_changes 0:1 1:1 2:1"), "format changes histogram");
  check(has(buf, "kqdiag collect calls=2 events=3 scans=9 waits=1 finds=4 wl_owner_scans=3"),
        "format collect aggregates");
  check(has(buf, "kqdiag requests workloop=2 kevent=2 manager=1"), "format requests");
  check(has(buf, "kqdiag filter -8 machport act=2 prod=2 del=2"), "format filter -8");
  check(has(buf, "kqdiag filter -7 timer act=1 prod=1 del=1"), "format filter -7");
  check(has(buf, "kqdiag filter -10 user act=1 prod=0 del=0"), "format filter -10");
  check(has(buf, "kqdiag filter -17 workloop act=1 prod=0 del=0"), "format filter -17");
  check(has(buf, "kqdiag kq 3 "), "format kq 3 line");
  check(has(buf, "kqdiag kq 5 wl=0xabc act=1 prod=0 del=0 calls=1 wlcalls=3 changes=3 "
                  "events=0 empty=1 rescans=1 scans=2 find=0 wlscans=3 rescan_scans=6 waits=1"),
        "format kq 5 line");

  char tiny[64];
  size_t m = diag_format(tiny, sizeof tiny);
  check(m == sizeof tiny - 1 && tiny[sizeof tiny - 1] == 0, "format truncates safely");
}

// Disabled default, reset/lifetime and the fork boundary.
void lifecycle() {
  diag_disable();
  check(!diag_on(), "disabled by default/disable");
  diag_note_activate(-8, 3, DiagSource::kPort);
  diag_note_watch(5, 0, 0, false);
  check(val(g_diag.kqs[3].activations) == 0 && val(g_diag.watch_passes) == 0,
        "disabled records nothing");

  diag_enable();
  diag_note_activate(-8, 3, DiagSource::kPort);
  check(val(g_diag.kqs[3].activations) == 1, "enable starts from zero");
  diag_note_activate(-8, 3, DiagSource::kPort);
  diag_clear();
  check(diag_on() && val(g_diag.kqs[3].activations) == 0, "clear keeps enabled, zeroes");
  diag_note_activate(-8, 3, DiagSource::kPort);
  check(val(g_diag.kqs[3].activations) == 1, "counts after clear");

  diag_enable();
  diag_note_activate(-8, 3, DiagSource::kPort);
  check(val(g_diag.kqs[3].activations) == 1, "enable resets lifetime totals");

  fflush(stdout);
  pid_t child = fork();
  if (child == 0) {
    // The child inherits the counters as they were at fork; reset_after_fork() does what
    // diag_clear() does here. Afterwards only the child's own work is counted.
    bool inherited = val(g_diag.kqs[3].activations) == 1 && diag_on();
    diag_clear();
    if (!inherited || !diag_on() || val(g_diag.kqs[3].activations) != 0) _exit(1);
    diag_note_activate(-17, 9, DiagSource::kWorkloop);
    if (val(g_diag.kqs[9].activations) != 1 || val(g_diag.kqs[3].activations) != 0) _exit(2);
    _exit(0);
  }
  int status = 0;
  waitpid(child, &status, 0);
  check(WIFEXITED(status) && WEXITSTATUS(status) == 0, "fork child counts only its own work");
  check(val(g_diag.kqs[3].activations) == 1 && val(g_diag.kqs[9].activations) == 0,
        "parent counters unchanged by the child");
}

}  // namespace

int main() {
  check(!diag_on(), "diagnostics off before enable");
  accounting();
  formatting();
  lifecycle();
  printf(g_failures ? "%d FAILED\n" : "done\n", g_failures);
  return g_failures ? 1 : 0;
}