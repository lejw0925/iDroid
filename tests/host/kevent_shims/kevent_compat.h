// SPDX-License-Identifier: GPL-3.0-or-later

// Test-only Linux-shaped ucontext/mcontext for compiling the real kernel/kevent.cpp on a
// Darwin host. Only the ABI shape the kernel headers assert is provided; the bounded
// scenario never enters guest signal handling.
#pragma once
#include <stdint.h>

#ifdef __APPLE__
#include <netinet/tcp.h>

#ifndef TCP_INFO
#define TCP_INFO 11
#define TCP_CLOSE 7
#define TCP_LISTEN 10
struct tcp_info {
  uint8_t tcpi_state;
};
#endif
#endif

#define _SYS_UCONTEXT_H_ 1
#define _STRUCT_UCONTEXT struct idroid_test_ucontext
#define __ARM_MCONTEXT_H_ 1
#define _STRUCT_MCONTEXT64 struct idroid_test_mcontext
#define _STRUCT_MCONTEXT _STRUCT_MCONTEXT64
#define _MCONTEXT_T 1

typedef struct idroid_test_mcontext {
  uint64_t __pad[1];  // fault/ESR area: regs starts at 8, as Linux arm64
  uint64_t regs[31];  // x0..x30, ends at 256
  uint64_t sp;
  uint64_t pc;
  uint64_t pstate;
  uint8_t reserved[4096] __attribute__((aligned(16)));
} mcontext_t;

struct idroid_test_ucontext {
  uint8_t __pad[176];  // uc_mcontext at 176, as kernel/signals.h asserts
  mcontext_t uc_mcontext;
};
typedef struct idroid_test_ucontext ucontext_t;
