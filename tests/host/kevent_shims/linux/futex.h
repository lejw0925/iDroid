// SPDX-License-Identifier: GPL-3.0-or-later

// Test-only futex constants for compiling kernel/kevent.cpp on Darwin. The bounded
// scenario is single-threaded at the kernel-lock level, so futex_call() is never needed
// for forward progress; Darwin's syscall(2) returns ENOSYS for the fake number.
#pragma once
#include <sys/types.h>
#include <unistd.h>

#ifndef SYS_futex
#define SYS_futex 202
#endif
#define FUTEX_WAIT 0
#define FUTEX_WAKE 1
#define FUTEX_WAIT_PRIVATE (FUTEX_WAIT | 128)
#define FUTEX_WAKE_PRIVATE (FUTEX_WAKE | 128)

pid_t gettid();

extern "C" int syscall(int, ...);
