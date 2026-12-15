// SPDX-License-Identifier: GPL-3.0-or-later

// Test-only epoll ABI for compiling kernel/kevent.cpp on Darwin. epoll_* are implemented
// by tests/host/keventinteg.cpp; the integration scenario drives user, mach-port and
// workloop paths, which do not depend on host epoll wakeups.
#pragma once
#include <cstdint>

struct epoll_event {
  uint32_t events;
  union {
    int fd;
    void* ptr;
    uint64_t u64;
  } data;
} __attribute__((packed));

enum : uint32_t {
  EPOLLIN = 0x001,
  EPOLLOUT = 0x004,
  EPOLLERR = 0x008,
  EPOLLHUP = 0x010,
  EPOLLRDHUP = 0x2000,
  EPOLLONESHOT = 1u << 30,
  EPOLLET = 1u << 31,
};
enum : int { EPOLL_CTL_ADD = 1, EPOLL_CTL_DEL = 2, EPOLL_CTL_MOD = 3, EPOLL_CLOEXEC = 0x80000 };

extern "C" int epoll_create1(int flags);
extern "C" int epoll_ctl(int epfd, int op, int fd, struct epoll_event* ev);
extern "C" int epoll_wait(int epfd, struct epoll_event* evs, int max, int timeout_ms);
