// SPDX-License-Identifier: GPL-3.0-or-later

// kqueue/kevent: knotes for mach ports and port sets, timers, user events and file
// descriptors (through a host epoll), on plain kqueues and on the process's workqueue
// kqueue, whose events are delivered to workqueue threads (WQ_FLAG_THREAD_KEVENT).
#pragma once
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <cstdio>

// The kernel build (Android/Linux) needs the trap result types. The header-only
// diagnostics below are also built by tests/host on a Mac, where trap.h's ucontext layout
// is Darwin's; there the declarations only need the types' names.
#if defined(__ANDROID__) || defined(__linux__)
#include "trap.h"
#else
namespace idroid::trap {
struct Sys;
struct Ctx;
}  // namespace idroid::trap
#endif

namespace idroid::kevent {

trap::Sys kqueue_create();
bool is_kqueue(int fd);
bool is_internal_fd(int fd);
// Register the process's NECP notification source on the existing epoll thread.
bool watch_network(int fd);
// After publishing a child or registering an EVFILT_PROC, enable the local
// process watcher. Safe before kqueue creation and while holding a table lock.
void watch_processes();
// Wake timer_main if running (without starting helper threads).
void wake_timers();
// A new stream socket: its read and write filters stay quiet until socket_ready (a connect,
// connectx or listen through any descriptor for it) or socket_connecting. Argument
// validation failures before connect leave it waiting. A child starts with none.
void socket_waiting(int fd);
void socket_ready(int fd);
// Track kqueue aliases and socket state across dup, replacement and spawn actions.
void fd_duplicated(int from, int to);
void fd_gone(int fd);
void socket_connecting(int fd);
// Before close or replacement: leave fd intact if moving an internal watch fails.
int fd_closed(int fd);
// The host file behind fd was replaced (dup3) while its knotes stay: registers the new one.
void fd_replaced(int fd);
trap::Sys workloop_ctl(const uint64_t* a);  // kqueue_workloop_ctl
// In a new process: no knotes, kqueues or helper threads.
void reset_after_fork();
trap::Sys kevent(trap::Ctx& c, int which, const uint64_t* a);  // which: 363/369/374

// Workqueue side: called when a worker starts or returns with KEVENT. Applies `changes`
// (kevent_qos_s[nchanges]) to the workqueue kqueue, then collects up to 16 ready events
// into list (kevent_qos_s[16]); message data goes downwards from data_top. Returns the
// count and the remaining data bytes in *data_left.
// `manager`: collect only the knotes registered for the event manager (their qos has
// _PTHREAD_PRIORITY_EVENT_MANAGER_FLAG), else only the others.
int workq_collect(uint64_t changes, int nchanges, uint64_t list, uint64_t data_buf,
                  uint64_t data_size, uint64_t* data_left, bool manager);

// Workloops: a thread serves the workloop `id`. Applies `changes` (from
// THREAD_WORKLOOP_RETURN when `returning`), then collects its events into list (the id
// goes in the 8 bytes before it). 0 events: the workloop needs no thread now.
int workloop_collect(uint64_t id, uint64_t changes, int nchanges, uint64_t list,
                     uint64_t data_buf, uint64_t data_size, uint64_t* data_left, bool returning,
                     uint32_t thread);
// Updates a workloop's tracked servicer/owner port when the serving thread's Mach port
// name changes (for example after the guest drops its TSD send right and calls thread_self).
void workloop_rebind_thread(uint64_t id, uint32_t old_thread, uint32_t new_thread);

// Applies changes to the workqueue kqueue only.
void workq_apply(uint64_t changes, int nchanges);

// Whether the workqueue kqueue has deliverable events (a worker should be requested).
bool workq_pending(bool manager);

// Logs this process's last delivered events and recent changes (for crash reports).
void dump_recent();

// ---- opt-in kqueue/kevent diagnostics ----------------------------------------------
//
// `ikernel --kstats` enables aggregate counters; `--kstats-window MS` additionally starts
// one reporter thread that sleeps MS (a single wake, no periodic work), writes the
// aggregate report to the kernel log and exits the process. Off by default: every record
// function below returns after one branch on a flag set before any helper thread starts,
// so the production path neither counts nor logs anything. The counters are plain
// per-process memory (never the shared arena); a forked child starts them at zero through
// reset_after_fork(). Only aggregate counts are kept: no guest contents, no per-event
// logging.
inline constexpr int kDiagKqs = 4096;    // one entry per kqueue slot (kMaxKqs in kevent.cpp)
inline constexpr int kDiagFilters = 32;  // index -filter: EVFILT_READ (-1) .. EVFILT_WORKLOOP (-17), 0 for other
inline constexpr int kDiagSources = 7;
inline constexpr int kDiagBatchCap = 32;  // the IPC watcher's ring drain bound

// Where an activation came from: the mach-port watcher, host epoll readiness, a timer
// expiry, a process event, a user trigger, or a workloop thread request.
enum class DiagSource : uint32_t { kOther = 0, kPort, kEpoll, kTimer, kProc, kUser, kWorkloop };

struct DiagFilterCounts {
  std::atomic<uint64_t> activations{0};
  std::atomic<uint64_t> produced{0};   // produce() returned an event
  std::atomic<uint64_t> delivered{0};  // handed to the guest in a collect result
};

struct DiagKqCounts {
  std::atomic<uint64_t> wl_id{0};  // the workloop id last seen on this slot (0: none)
  std::atomic<uint64_t> activations{0};
  std::atomic<uint64_t> produced{0};
  std::atomic<uint64_t> delivered{0};
  std::atomic<uint64_t> collects{0};     // collect() calls
  std::atomic<uint64_t> wl_collects{0};  // workloop_collect() calls
  std::atomic<uint64_t> changes{0};      // workloop changes applied (nchanges sum)
  std::atomic<uint64_t> events{0};       // collect() return counts summed
  std::atomic<uint64_t> empty{0};        // workloop collects that returned 0
  std::atomic<uint64_t> rescans{0};      // empty workloop returns that rescanned the knotes
  std::atomic<uint64_t> scan_knotes{0};  // knotes examined by collect()'s candidate loops
  std::atomic<uint64_t> rescan_scans{0}; // knotes examined by the empty-return rescan
  std::atomic<uint64_t> find_scans{0};   // knotes examined by find()
  std::atomic<uint64_t> wl_scans{0};     // knotes examined by wl_lock_owner()
  std::atomic<uint64_t> waits{0};        // no event: the collector slept on this kqueue
  std::atomic<uint32_t> max_collect{0};  // largest collect() return
};

struct DiagCounters {
  std::atomic<bool> enabled{false};
  std::atomic<uint64_t> sources[kDiagSources] = {};
  DiagFilterCounts filters[kDiagFilters];
  DiagKqCounts kqs[kDiagKqs];

  // IPC watcher (`ipc::watch_main`): one pass per wake.
  std::atomic<uint64_t> watch_passes{0};
  std::atomic<uint64_t> watch_batches{0};
  std::atomic<uint64_t> watch_ports{0};  // port-ready callbacks delivered (ring + overflow)
  std::atomic<uint32_t> watch_max_batch{0};
  std::atomic<uint32_t> watch_hist[kDiagBatchCap + 1] = {};
  std::atomic<uint64_t> watch_overflow_passes{0};
  std::atomic<uint64_t> watch_overflow_callbacks{0};  // callbacks an overflow rescan fired
  std::atomic<uint64_t> watch_overflow_scanned{0};    // ports examined by an overflow rescan

  // Workloop collects: the return count and the change batches.
  std::atomic<uint64_t> wl_collects{0};
  std::atomic<uint64_t> wl_returning{0};
  std::atomic<uint64_t> wl_changes{0};
  std::atomic<uint64_t> wl_events{0};
  std::atomic<uint64_t> wl_errors{0};
  std::atomic<uint64_t> wl_empty{0};
  std::atomic<uint64_t> wl_rescans{0};
  std::atomic<uint64_t> wl_rescan_scans{0};
  std::atomic<uint64_t> wl_owner_scans{0};
  std::atomic<uint32_t> wl_return_hist[17] = {};   // returned n, 16 = 16+
  std::atomic<uint32_t> wl_changes_hist[9] = {};  // nchanges, 8 = 8+

  // All collects (waiting kqueues and the workqueue included).
  std::atomic<uint64_t> collect_calls{0};
  std::atomic<uint64_t> collect_events{0};
  std::atomic<uint64_t> collect_scans{0};
  std::atomic<uint64_t> collect_waits{0};
  std::atomic<uint64_t> collect_finds{0};

  // Requests made to the workqueue.
  std::atomic<uint64_t> wl_requests{0};
  std::atomic<uint64_t> kevent_requests{0};
  std::atomic<uint64_t> manager_requests{0};
};

inline DiagCounters g_diag{};

inline bool diag_on() { return g_diag.enabled.load(std::memory_order_relaxed); }

// Zeroes one kqueue slot's counters. Used by the full reset and when a slot is allocated
// or reclaimed, so a later workloop on the same slot never inherits the previous one's
// counts (and no report attributes them to its new id).
inline void diag_clear_kq(int kq) {
  if (kq < 0 || kq >= kDiagKqs) return;
  DiagKqCounts& q = g_diag.kqs[kq];
  q.wl_id.store(0, std::memory_order_relaxed);
  q.activations.store(0, std::memory_order_relaxed);
  q.produced.store(0, std::memory_order_relaxed);
  q.delivered.store(0, std::memory_order_relaxed);
  q.collects.store(0, std::memory_order_relaxed);
  q.wl_collects.store(0, std::memory_order_relaxed);
  q.changes.store(0, std::memory_order_relaxed);
  q.events.store(0, std::memory_order_relaxed);
  q.empty.store(0, std::memory_order_relaxed);
  q.rescans.store(0, std::memory_order_relaxed);
  q.scan_knotes.store(0, std::memory_order_relaxed);
  q.rescan_scans.store(0, std::memory_order_relaxed);
  q.find_scans.store(0, std::memory_order_relaxed);
  q.wl_scans.store(0, std::memory_order_relaxed);
  q.waits.store(0, std::memory_order_relaxed);
  q.max_collect.store(0, std::memory_order_relaxed);
}

// Zeroes the process-wide counters (everything but the per-kqueue slots).
inline void diag_clear_globals() {
  for (auto& v : g_diag.sources) v.store(0, std::memory_order_relaxed);
  for (auto& f : g_diag.filters) {
    f.activations.store(0, std::memory_order_relaxed);
    f.produced.store(0, std::memory_order_relaxed);
    f.delivered.store(0, std::memory_order_relaxed);
  }
  g_diag.watch_passes.store(0, std::memory_order_relaxed);
  g_diag.watch_batches.store(0, std::memory_order_relaxed);
  g_diag.watch_ports.store(0, std::memory_order_relaxed);
  g_diag.watch_max_batch.store(0, std::memory_order_relaxed);
  for (auto& v : g_diag.watch_hist) v.store(0, std::memory_order_relaxed);
  g_diag.watch_overflow_passes.store(0, std::memory_order_relaxed);
  g_diag.watch_overflow_callbacks.store(0, std::memory_order_relaxed);
  g_diag.watch_overflow_scanned.store(0, std::memory_order_relaxed);
  g_diag.wl_collects.store(0, std::memory_order_relaxed);
  g_diag.wl_returning.store(0, std::memory_order_relaxed);
  g_diag.wl_changes.store(0, std::memory_order_relaxed);
  g_diag.wl_events.store(0, std::memory_order_relaxed);
  g_diag.wl_errors.store(0, std::memory_order_relaxed);
  g_diag.wl_empty.store(0, std::memory_order_relaxed);
  g_diag.wl_rescans.store(0, std::memory_order_relaxed);
  g_diag.wl_rescan_scans.store(0, std::memory_order_relaxed);
  g_diag.wl_owner_scans.store(0, std::memory_order_relaxed);
  for (auto& v : g_diag.wl_return_hist) v.store(0, std::memory_order_relaxed);
  for (auto& v : g_diag.wl_changes_hist) v.store(0, std::memory_order_relaxed);
  g_diag.collect_calls.store(0, std::memory_order_relaxed);
  g_diag.collect_events.store(0, std::memory_order_relaxed);
  g_diag.collect_scans.store(0, std::memory_order_relaxed);
  g_diag.collect_waits.store(0, std::memory_order_relaxed);
  g_diag.collect_finds.store(0, std::memory_order_relaxed);
  g_diag.wl_requests.store(0, std::memory_order_relaxed);
  g_diag.kevent_requests.store(0, std::memory_order_relaxed);
  g_diag.manager_requests.store(0, std::memory_order_relaxed);
}

// Zeroes every counter without changing whether diagnostics are enabled.
inline void diag_clear() {
  bool was = g_diag.enabled.exchange(false, std::memory_order_relaxed);
  for (int q = 0; q < kDiagKqs; ++q) diag_clear_kq(q);
  diag_clear_globals();
  g_diag.enabled.store(was, std::memory_order_relaxed);
}

// A kqueue slot is being allocated (or a workloop slot reclaimed): forget its old counts.
// No-op when diagnostics are off, so the default path pays only the flag check.
inline void diag_forget_kq(int kq) {
  if (!diag_on()) return;
  diag_clear_kq(kq);
}

// The fork/exec boundary: a child keeps the enabled flag but counts only its own work.
// Nothing is read or written when diagnostics are off. Only slots the parent could have
// recorded are cleared: g_kq_end is the highest kqueue slot ever allocated (it only grows,
// and counters can only name slots below it), so a child does not dirty the whole table.
inline void diag_reset_after_fork(int kq_end) {
  if (!diag_on()) return;
  if (kq_end > kDiagKqs) kq_end = kDiagKqs;
  for (int q = 0; q < kq_end; ++q) diag_clear_kq(q);
  diag_clear_globals();
}

inline void diag_enable() {
  diag_clear();
  g_diag.enabled.store(true, std::memory_order_relaxed);
}

inline void diag_disable() {
  g_diag.enabled.store(false, std::memory_order_relaxed);
  diag_clear();
}

// One activation of a knote: by filter, by kqueue slot and by event source.
inline void diag_note_activate(int filter, int kq, DiagSource source) {
  if (!diag_on()) return;
  unsigned s = static_cast<unsigned>(source);
  g_diag.sources[s < kDiagSources ? s : 0].fetch_add(1, std::memory_order_relaxed);
  int fi = (filter < 0 && filter > -kDiagFilters) ? -filter : 0;
  g_diag.filters[fi].activations.fetch_add(1, std::memory_order_relaxed);
  if (kq >= 0 && kq < kDiagKqs) g_diag.kqs[kq].activations.fetch_add(1, std::memory_order_relaxed);
}

// produce() handed out an event for a knote of `filter` on kq `kq`.
inline void diag_note_produce(int filter, int kq) {
  if (!diag_on()) return;
  int fi = (filter < 0 && filter > -kDiagFilters) ? -filter : 0;
  g_diag.filters[fi].produced.fetch_add(1, std::memory_order_relaxed);
  if (kq >= 0 && kq < kDiagKqs) g_diag.kqs[kq].produced.fetch_add(1, std::memory_order_relaxed);
}

// An event was put in the collect() result.
inline void diag_note_delivered(int filter, int kq) {
  if (!diag_on()) return;
  int fi = (filter < 0 && filter > -kDiagFilters) ? -filter : 0;
  g_diag.filters[fi].delivered.fetch_add(1, std::memory_order_relaxed);
  if (kq >= 0 && kq < kDiagKqs) g_diag.kqs[kq].delivered.fetch_add(1, std::memory_order_relaxed);
}

// One collect(): knotes examined by its two candidate scans and the events returned.
inline void diag_note_collect(int kq, uint32_t scanned, uint32_t events) {
  if (!diag_on()) return;
  g_diag.collect_calls.fetch_add(1, std::memory_order_relaxed);
  g_diag.collect_scans.fetch_add(scanned, std::memory_order_relaxed);
  g_diag.collect_events.fetch_add(events, std::memory_order_relaxed);
  if (kq < 0 || kq >= kDiagKqs) return;
  DiagKqCounts& q = g_diag.kqs[kq];
  q.collects.fetch_add(1, std::memory_order_relaxed);
  q.scan_knotes.fetch_add(scanned, std::memory_order_relaxed);
  q.events.fetch_add(events, std::memory_order_relaxed);
  uint32_t prev = q.max_collect.load(std::memory_order_relaxed);
  while (events > prev && !q.max_collect.compare_exchange_weak(prev, events, std::memory_order_relaxed)) {}
}

inline void diag_note_collect_wait(int kq) {
  if (!diag_on()) return;
  g_diag.collect_waits.fetch_add(1, std::memory_order_relaxed);
  if (kq >= 0 && kq < kDiagKqs) g_diag.kqs[kq].waits.fetch_add(1, std::memory_order_relaxed);
}

// One find(): how many knotes its list walk examined.
inline void diag_note_find(int kq, uint32_t scanned) {
  if (!diag_on()) return;
  g_diag.collect_finds.fetch_add(scanned, std::memory_order_relaxed);
  if (kq >= 0 && kq < kDiagKqs) g_diag.kqs[kq].find_scans.fetch_add(scanned, std::memory_order_relaxed);
}

// One wl_lock_owner() walk.
inline void diag_note_wl_owner_scan(int kq, uint32_t scanned) {
  if (!diag_on()) return;
  g_diag.wl_owner_scans.fetch_add(scanned, std::memory_order_relaxed);
  if (kq >= 0 && kq < kDiagKqs) g_diag.kqs[kq].wl_scans.fetch_add(scanned, std::memory_order_relaxed);
}

// One workloop_collect(): the change batch, the return count and the events in it.
inline void diag_note_wl_collect(int kq, uint32_t nchanges, uint32_t returned, uint32_t events,
                                 uint32_t errors, bool returning) {
  if (!diag_on()) return;
  g_diag.wl_collects.fetch_add(1, std::memory_order_relaxed);
  if (returning) g_diag.wl_returning.fetch_add(1, std::memory_order_relaxed);
  g_diag.wl_changes.fetch_add(nchanges, std::memory_order_relaxed);
  g_diag.wl_events.fetch_add(events, std::memory_order_relaxed);
  g_diag.wl_errors.fetch_add(errors, std::memory_order_relaxed);
  if (returned == 0) g_diag.wl_empty.fetch_add(1, std::memory_order_relaxed);
  g_diag.wl_return_hist[returned > 16 ? 16 : returned].fetch_add(1, std::memory_order_relaxed);
  g_diag.wl_changes_hist[nchanges > 8 ? 8 : nchanges].fetch_add(1, std::memory_order_relaxed);
  if (kq < 0 || kq >= kDiagKqs) return;
  DiagKqCounts& q = g_diag.kqs[kq];
  q.wl_collects.fetch_add(1, std::memory_order_relaxed);
  q.changes.fetch_add(nchanges, std::memory_order_relaxed);
  if (returned == 0) q.empty.fetch_add(1, std::memory_order_relaxed);
}

// The workloop returned 0 and rescanned its knotes to decide whether another thread is
// needed. `scanned`: knotes examined by the rescan loop.
inline void diag_note_wl_rescan(int kq, uint32_t scanned) {
  if (!diag_on()) return;
  g_diag.wl_rescans.fetch_add(1, std::memory_order_relaxed);
  g_diag.wl_rescan_scans.fetch_add(scanned, std::memory_order_relaxed);
  if (kq >= 0 && kq < kDiagKqs) {
    g_diag.kqs[kq].rescans.fetch_add(1, std::memory_order_relaxed);
    g_diag.kqs[kq].rescan_scans.fetch_add(scanned, std::memory_order_relaxed);
  }
}

inline void diag_note_wl_id(int kq, uint64_t id) {
  if (!diag_on() || kq < 0 || kq >= kDiagKqs) return;
  g_diag.kqs[kq].wl_id.store(id, std::memory_order_relaxed);
}

// One IPC watcher pass: the ring batch drained, the overflow rescan's callbacks and scan
// work, and whether this pass ran one. `watch_ports` counts every port-ready callback
// delivered (ring batch + overflow callbacks); the batch histogram covers the ring drain.
inline void diag_note_watch(uint32_t ring_batch, uint32_t overflow_callbacks,
                            uint32_t overflow_scanned, bool overflow_pass) {
  if (!diag_on()) return;
  g_diag.watch_passes.fetch_add(1, std::memory_order_relaxed);
  if (ring_batch) g_diag.watch_batches.fetch_add(1, std::memory_order_relaxed);
  g_diag.watch_ports.fetch_add(ring_batch + overflow_callbacks, std::memory_order_relaxed);
  g_diag.watch_overflow_callbacks.fetch_add(overflow_callbacks, std::memory_order_relaxed);
  uint32_t b = ring_batch > kDiagBatchCap ? kDiagBatchCap : ring_batch;
  g_diag.watch_hist[b].fetch_add(1, std::memory_order_relaxed);
  uint32_t prev = g_diag.watch_max_batch.load(std::memory_order_relaxed);
  while (ring_batch > prev &&
         !g_diag.watch_max_batch.compare_exchange_weak(prev, ring_batch, std::memory_order_relaxed)) {}
  if (overflow_pass) {
    g_diag.watch_overflow_passes.fetch_add(1, std::memory_order_relaxed);
    g_diag.watch_overflow_scanned.fetch_add(overflow_scanned, std::memory_order_relaxed);
  }
}

inline void diag_note_wl_request() {
  if (!diag_on()) return;
  g_diag.wl_requests.fetch_add(1, std::memory_order_relaxed);
}

inline void diag_note_kevent_request(bool manager) {
  if (!diag_on()) return;
  g_diag.kevent_requests.fetch_add(1, std::memory_order_relaxed);
  if (manager) g_diag.manager_requests.fetch_add(1, std::memory_order_relaxed);
}

inline const char* diag_filter_name(int filter) {
  switch (filter) {
    case -1: return "read";
    case -2: return "write";
    case -4: return "vnode";
    case -5: return "proc";
    case -6: return "signal";
    case -7: return "timer";
    case -8: return "machport";
    case -9: return "fs";
    case -10: return "user";
    case -12: return "vm";
    case -13: return "sock";
    case -14: return "memorystatus";
    case -15: return "except";
    case -17: return "workloop";
    default: return "other";
  }
}

inline const char* diag_source_name(DiagSource s) {
  switch (s) {
    case DiagSource::kPort: return "port";
    case DiagSource::kEpoll: return "epoll";
    case DiagSource::kTimer: return "timer";
    case DiagSource::kProc: return "proc";
    case DiagSource::kUser: return "user";
    case DiagSource::kWorkloop: return "workloop";
    default: return "other";
  }
}

// Writes the stable aggregate report (`kqdiag ...` lines) into out; returns the bytes
// written excluding the terminating NUL. Per-kqueue lines are bounded to 64; the rest are
// summarized as `kqdiag kq_omitted N`.
inline size_t diag_format(char* out, size_t cap) {
  if (!out || cap < 2) return 0;
  size_t used = 0;
  auto add = [&](const char* fmt, auto... args) {
    if (used + 1 >= cap) return;
    size_t room = cap - used;
    int n = std::snprintf(out + used, room, fmt, args...);
    if (n <= 0) return;
    size_t take = static_cast<size_t>(n);
    used += take < room ? take : room - 1;
  };
  auto load = [](const std::atomic<uint64_t>& v) { return static_cast<unsigned long long>(v.load(std::memory_order_relaxed)); };
  // A literal with no conversions; keeps the format-security check quiet on the
  // variadic overload below.
  auto raw = [&](const char* text) {
    if (used + 1 >= cap) return;
    size_t room = cap - used;
    int n = std::snprintf(out + used, room, "%s", text);
    if (n > 0) used += static_cast<size_t>(n) < room ? static_cast<size_t>(n) : room - 1;
  };

  add("kqdiag enabled filters=%d kqs=%d sources=%d\n", kDiagFilters, kDiagKqs, kDiagSources);
  raw("kqdiag source");
  for (int s = 0; s < kDiagSources; ++s)
    add(" %s=%llu", diag_source_name(static_cast<DiagSource>(s)),
        load(g_diag.sources[s]));
  raw("\n");
  add("kqdiag watch passes=%llu batches=%llu callbacks=%llu max_batch=%u overflow_passes=%llu "
      "overflow_callbacks=%llu overflow_scanned=%llu\n",
      load(g_diag.watch_passes), load(g_diag.watch_batches), load(g_diag.watch_ports),
      static_cast<unsigned>(g_diag.watch_max_batch.load(std::memory_order_relaxed)),
      load(g_diag.watch_overflow_passes), load(g_diag.watch_overflow_callbacks),
      load(g_diag.watch_overflow_scanned));
  raw("kqdiag watch_batch");
  for (int b = 0; b <= kDiagBatchCap; ++b)
    add(" %d:%u", b, static_cast<unsigned>(g_diag.watch_hist[b].load(std::memory_order_relaxed)));
  raw("\n");
  add("kqdiag workloop calls=%llu returning=%llu changes=%llu events=%llu empty=%llu "
      "errors=%llu rescans=%llu rescan_knotes=%llu\n",
      load(g_diag.wl_collects), load(g_diag.wl_returning), load(g_diag.wl_changes),
      load(g_diag.wl_events), load(g_diag.wl_empty), load(g_diag.wl_errors),
      load(g_diag.wl_rescans), load(g_diag.wl_rescan_scans));
  raw("kqdiag workloop_return");
  for (int n = 0; n <= 16; ++n)
    add(" %d:%u", n, static_cast<unsigned>(g_diag.wl_return_hist[n].load(std::memory_order_relaxed)));
  raw("\n");
  raw("kqdiag workloop_changes");
  for (int n = 0; n <= 8; ++n)
    add(" %d:%u", n, static_cast<unsigned>(g_diag.wl_changes_hist[n].load(std::memory_order_relaxed)));
  raw("\n");
  add("kqdiag collect calls=%llu events=%llu scans=%llu waits=%llu finds=%llu "
      "wl_owner_scans=%llu\n",
      load(g_diag.collect_calls), load(g_diag.collect_events), load(g_diag.collect_scans),
      load(g_diag.collect_waits), load(g_diag.collect_finds), load(g_diag.wl_owner_scans));
  add("kqdiag requests workloop=%llu kevent=%llu manager=%llu\n",
      load(g_diag.wl_requests), load(g_diag.kevent_requests), load(g_diag.manager_requests));

  for (int f = 0; f < kDiagFilters; ++f) {
    const DiagFilterCounts& c = g_diag.filters[f];
    unsigned long long act = load(c.activations), prod = load(c.produced), del = load(c.delivered);
    if (!act && !prod && !del) continue;
    int filter = f ? -f : 0;
    add("kqdiag filter %d %s act=%llu prod=%llu del=%llu\n", filter, diag_filter_name(filter),
        act, prod, del);
  }

  int shown = 0, omitted = 0;
  for (int q = 0; q < kDiagKqs; ++q) {
    const DiagKqCounts& c = g_diag.kqs[q];
    unsigned long long act = load(c.activations), prod = load(c.produced), del = load(c.delivered);
    if (!act && !prod && !del && !load(c.collects) && !load(c.changes) && !load(c.rescans))
      continue;
    if (shown >= 64) {
      ++omitted;
      continue;
    }
    ++shown;
    add("kqdiag kq %d wl=%#llx act=%llu prod=%llu del=%llu calls=%llu wlcalls=%llu "
        "changes=%llu events=%llu empty=%llu rescans=%llu scans=%llu find=%llu wlscans=%llu "
        "rescan_scans=%llu waits=%llu max_collect=%u\n",
        q, load(c.wl_id), act, prod, del, load(c.collects), load(c.wl_collects),
        load(c.changes), load(c.events), load(c.empty), load(c.rescans), load(c.scan_knotes),
        load(c.find_scans), load(c.wl_scans), load(c.rescan_scans), load(c.waits),
        static_cast<unsigned>(c.max_collect.load(std::memory_order_relaxed)));
  }
  if (omitted) add("kqdiag kq_omitted %d\n", omitted);
  if (used < cap) out[used] = 0;
  return used;
}

// Writes the report to the kernel log (the private dup of stderr). No-op unless enabled.
void diag_report();
// Enables the counters and starts the one-shot reporter that, after `ms`, reports and
// exits the process (`--kstats-window`). Only called from the first process at startup.
void diag_start_window(uint32_t ms);

}  // namespace idroid::kevent
