#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# Bounded host integration scenario for the real kernel/kevent.cpp: EVFILT_USER NOTE_TRIGGER,
# EVFILT_MACHPORT readiness through the production port_ready hook, and workloop empty-return
# rescans, with the aggregate report printed. The shims supply only OS primitives; the kernel
# services are doubles in keventinteg.cpp. Darwin host only (the shims are Linux-shaped).
#   tests/host/keventinteg.sh
set -e
cd "$(dirname "$0")/../.."
mkdir -p build/host
c++ -std=gnu++20 -O2 -Wall -Wextra -Wno-unused-parameter -D_XOPEN_SOURCE=700 \
  -include tests/host/kevent_shims/kevent_compat.h -Itests/host/kevent_shims -Ikernel \
  tests/host/keventinteg.cpp kernel/kevent.cpp -o build/host/keventinteg -pthread
exec build/host/keventinteg
