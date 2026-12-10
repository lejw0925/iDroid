// SPDX-License-Identifier: GPL-3.0-or-later

#pragma once

#include <stdint.h>

#include <chrono>
#include <condition_variable>
#include <map>
#include <mutex>

// Couples each present to the window draw that read its surface. Late completions are discarded
// once the caller has timed out. The GPU callback never takes the display or link locks.
class PresentCopies {
 public:
  void expect(uint64_t seqno) {
    std::lock_guard<std::mutex> hold(lock_);
    pending_.emplace(seqno, false);
  }

  void complete(uint64_t seqno) {
    std::lock_guard<std::mutex> hold(lock_);
    auto it = pending_.find(seqno);
    if (it != pending_.end() && !it->second) {
      it->second = true;
      changed_.notify_all();
    }
  }

  bool wait(uint64_t seqno, std::chrono::milliseconds timeout) {
    std::unique_lock<std::mutex> hold(lock_);
    auto it = pending_.find(seqno);
    if (it == pending_.end()) return false;
    const bool copied = changed_.wait_for(hold, timeout, [&] { return it->second; });
    pending_.erase(it);
    return copied;
  }

 private:
  std::mutex lock_;
  std::condition_variable changed_;
  std::map<uint64_t, bool> pending_;
};
