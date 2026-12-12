// SPDX-License-Identifier: GPL-3.0-or-later

// Enough of the JNI header for display.c to compile and run on a test host: the entry points
// it calls, with the tables a test fills in itself. Not the NDK's jni.h, which needs a VM.
#pragma once
#include <stdint.h>

typedef void* jobject;
typedef jobject jclass;
typedef void* jmethodID;
typedef void* jfieldID;
typedef int32_t jint;
typedef int64_t jlong;
typedef uint8_t jboolean;
typedef float jfloat;
typedef double jdouble;

struct JNIInvokeInterface_;
struct JNINativeInterface_;
typedef const struct JNINativeInterface_* JNIEnv;
typedef const struct JNIInvokeInterface_* JavaVM;

enum { JNI_OK = 0, JNI_VERSION_1_6 = 0x00010006 };

struct JNIInvokeInterface_ {
  void* reserved0;
  void* reserved1;
  void* reserved2;
  jint (*DestroyJavaVM)(JavaVM*);
  jint (*AttachCurrentThread)(JavaVM*, void* env, void* args);
  jint (*DetachCurrentThread)(JavaVM*);
  jint (*GetEnv)(JavaVM*, void** env, jint version);
  jint (*AttachCurrentThreadAsDaemon)(JavaVM*, void* env, void* args);
};

struct JNINativeInterface_ {
  void* reserved0;
  void* reserved1;
  void* reserved2;
  void* reserved3;
  jint (*GetJavaVM)(JNIEnv*, JavaVM**);
  jclass (*NewGlobalRef)(JNIEnv*, jobject);
  jmethodID (*GetStaticMethodID)(JNIEnv*, jclass, const char* name, const char* sig);
  void (*ExceptionClear)(JNIEnv*);
  void (*CallStaticVoidMethod)(JNIEnv*, jclass, jmethodID, ...);
};

// Android's headers spell these for arm64: nothing to add on the hosts this test builds for.
#define JNIEXPORT
#define JNICALL