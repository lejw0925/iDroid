// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once

#define ANDROID_LOG_INFO 4

int __android_log_print(int prio, const char* tag, const char* fmt, ...);