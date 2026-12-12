// SPDX-License-Identifier: GPL-3.0-or-later
#pragma once
#include <jni.h>

#include "native_window.h"

ANativeWindow* ANativeWindow_fromSurface(JNIEnv* env, jobject surface);
void ANativeWindow_release(ANativeWindow* window);