// SPDX-License-Identifier: GPL-3.0-or-later

// Test-only eventfd ABI for compiling kernel/kevent.cpp on Darwin.
#pragma once

enum : int { EFD_CLOEXEC = 0x80000, EFD_NONBLOCK = 0x800 };
extern "C" int eventfd(unsigned int init, int flags);
