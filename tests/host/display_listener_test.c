// SPDX-License-Identifier: GPL-3.0-or-later

// Host regression for the display link's listener lifecycle (app/jni/display.c).
//
// The app listens for the GPU host on one abstract unix socket. A transient error while
// accepting (the process momentarily out of descriptors, a connection withdrawn before it was
// taken) or while opening the socket (socket/bind/listen) must not end the link for the rest of
// the app's life, and a listener thread that could not be created must be tried again when the
// panel's surface is attached next. The test includes the real display.c, replaces only the
// four socket calls and pthread_create, injects one failure, and then speaks the link protocol
// (kernel/display_link.h) as a host does: the "showing" announcement, a buffer, a frame, and
// the frame's release. The release only reaches the host if the accepted connection, the
// buffer's generation and the frame's ownership all survived the failure.
//
// Build and run (no NDK, no device):
//   cc -std=gnu11 -O2 -Wall -Wextra -pthread -I tests/host/display_stubs \
//      -o build/host/display_listener_test tests/host/display_listener_test.c
//   build/host/display_listener_test
//
// Each case runs in a child of its own: a listener that retries forever is left running when
// the case ends, and the next case starts from a fresh copy of the library's state.
#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#if !defined(__linux__)
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  // syscall(SYS_gettid): Linux's

#ifndef POLLRDHUP
#define POLLRDHUP 0
#endif
#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0
#endif
#ifndef MSG_CMSG_CLOEXEC
#define MSG_CMSG_CLOEXEC 0
#endif
#ifndef SOCK_CLOEXEC
#define SOCK_CLOEXEC 0
#endif
#ifndef SYS_gettid
#define SYS_gettid 0x7ffffff0  // Darwin's syscall() answers ENOSYS for a number it has none of
#endif

// The cpufreq scan's mask types: the test host has no cpufreq, so the scan finds nothing and
// the masks are never used. They only have to compile.
typedef struct {
  unsigned long bits[16];
} cpu_set_t;
#define CPU_SETSIZE 1024
#define CPU_ZERO(set) memset((set), 0, sizeof *(set))
#define CPU_SET(cpu, set) ((set)->bits[(cpu) / (8 * sizeof(unsigned long))] |= 1ul << ((cpu) % (8 * sizeof(unsigned long))))
#define CPU_COUNT(set) cpu_set_count_(set)
#define CPU_OR(dst, a, b) cpu_set_or_((dst), (a), (b))
#define CPU_AND(dst, a, b) cpu_set_and_((dst), (a), (b))

static inline int cpu_set_count_(const cpu_set_t* set) {
  int n = 0;
  for (size_t i = 0; i < sizeof set->bits / sizeof set->bits[0]; ++i)
    for (unsigned long w = set->bits[i]; w; w &= w - 1) ++n;
  return n;
}
static inline void cpu_set_or_(cpu_set_t* dst, const cpu_set_t* a, const cpu_set_t* b) {
  for (size_t i = 0; i < sizeof dst->bits / sizeof dst->bits[0]; ++i) dst->bits[i] = a->bits[i] | b->bits[i];
}
static inline void cpu_set_and_(cpu_set_t* dst, const cpu_set_t* a, const cpu_set_t* b) {
  for (size_t i = 0; i < sizeof dst->bits / sizeof dst->bits[0]; ++i) dst->bits[i] = a->bits[i] & b->bits[i];
}
static inline int sched_setaffinity(int pid, size_t size, const cpu_set_t* set) {
  (void)pid, (void)size, (void)set;
  return -1;
}
static inline int sched_getaffinity(int pid, size_t size, cpu_set_t* set) {
  (void)pid, (void)size, (void)set;
  return -1;
}
#endif

#include <android/choreographer.h>
#include <android/hardware_buffer.h>
#include <android/log.h>
#include <android/native_window_jni.h>
#include <android/surface_control.h>
#include <jni.h>

// ---- the Android pieces display.c links against, in as much as the listener needs them ----

static int g_error_logs;  // display-link failure lines, for the no-log-spam check

int __android_log_print(int prio, const char* tag, const char* fmt, ...) {
  (void)prio;
  if (strstr(fmt, "display link:") && (strstr(fmt, "cannot") || strstr(fmt, "accept:")))
    __atomic_add_fetch(&g_error_logs, 1, __ATOMIC_RELAXED);
  va_list args;
  va_start(args, fmt);
  fprintf(stderr, "%s: ", tag);
  vfprintf(stderr, fmt, args);
  fputc('\n', stderr);
  va_end(args);
  return 0;
}

// A buffer is the descriptor the host sent: the frames in this test give it straight back.
struct AHardwareBuffer {
  int fd;
};

struct ANativeWindow {
  int unused;
};
struct ASurfaceControl {
  int unused;
};
struct ASurfaceTransaction {
  int unused;
};
struct ASurfaceTransactionStats {
  int unused;
};

ANativeWindow* ANativeWindow_fromSurface(JNIEnv* env, jobject surface) {
  (void)env, (void)surface;
  return NULL;
}
void ANativeWindow_release(ANativeWindow* window) { free(window); }
ASurfaceControl* ASurfaceControl_createFromWindow(ANativeWindow* window, const char* debug_name) {
  (void)window, (void)debug_name;
  return NULL;
}
void ASurfaceControl_release(ASurfaceControl* control) { free(control); }
ASurfaceTransaction* ASurfaceTransaction_create(void) { return NULL; }
void ASurfaceTransaction_delete(ASurfaceTransaction* transaction) { free(transaction); }
void ASurfaceTransaction_apply(ASurfaceTransaction* transaction) { (void)transaction; }
void ASurfaceTransaction_reparent(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                  ASurfaceControl* new_parent) {
  (void)transaction, (void)control, (void)new_parent;
}
void ASurfaceTransaction_setVisibility(ASurfaceTransaction* transaction, ASurfaceControl* control, int8_t visibility) {
  (void)transaction, (void)control, (void)visibility;
}
void ASurfaceTransaction_setBufferAlpha(ASurfaceTransaction* transaction, ASurfaceControl* control, float alpha) {
  (void)transaction, (void)control, (void)alpha;
}
void ASurfaceTransaction_setZOrder(ASurfaceTransaction* transaction, ASurfaceControl* control, int32_t z_order) {
  (void)transaction, (void)control, (void)z_order;
}
void ASurfaceTransaction_setGeometry(ASurfaceTransaction* transaction, ASurfaceControl* control, const ARect* source,
                                     const ARect* destination, int32_t transform) {
  (void)transaction, (void)control, (void)source, (void)destination, (void)transform;
}
void ASurfaceTransaction_setBuffer(ASurfaceTransaction* transaction, ASurfaceControl* control, AHardwareBuffer* buffer,
                                   int fence) {
  (void)transaction, (void)control, (void)buffer, (void)fence;
}
void ASurfaceTransaction_setBufferTransparency(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                               int8_t transparency) {
  (void)transaction, (void)control, (void)transparency;
}
void ASurfaceTransaction_setOnComplete(ASurfaceTransaction* transaction, void* context,
                                       ASurfaceTransaction_OnComplete on_complete) {
  (void)transaction, (void)context, (void)on_complete;
}
void ASurfaceTransaction_setDesiredPresentTime(ASurfaceTransaction* transaction, int64_t desired_present_time) {
  (void)transaction, (void)desired_present_time;
}
void ASurfaceTransaction_setFrameRate(ASurfaceTransaction* transaction, ASurfaceControl* control, float frame_rate,
                                      int8_t compatibility) {
  (void)transaction, (void)control, (void)frame_rate, (void)compatibility;
}
void ASurfaceTransaction_setFrameRateWithChangeStrategy(ASurfaceTransaction* transaction, ASurfaceControl* control,
                                                        float frame_rate, int8_t compatibility,
                                                        int8_t change_frame_rate_strategy) {
  (void)transaction, (void)control, (void)frame_rate, (void)compatibility, (void)change_frame_rate_strategy;
}
void ASurfaceTransaction_setFrameTimeline(ASurfaceTransaction* transaction, AVsyncId vsync_id) {
  (void)transaction, (void)vsync_id;
}
int ASurfaceTransactionStats_getPreviousReleaseFenceFd(ASurfaceTransactionStats* stats, ASurfaceControl* control) {
  (void)stats, (void)control;
  return -1;
}

AChoreographer* AChoreographer_getInstance(void) { return NULL; }
void AChoreographer_postVsyncCallback(AChoreographer* choreographer, AChoreographer_vsyncCallback callback,
                                      void* data) {
  (void)choreographer, (void)callback, (void)data;
}

// The host sends the buffer's handle as a descriptor: keep it until display.c releases it.
int AHardwareBuffer_recvHandleFromUnixSocket(int sock, AHardwareBuffer** out) {
  char byte;
  struct iovec iov = {&byte, sizeof byte};
  _Alignas(struct cmsghdr) char control[CMSG_SPACE(sizeof(int))];
  struct msghdr msg = {0};
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control;
  msg.msg_controllen = sizeof control;
  ssize_t n;
  do n = recvmsg(sock, &msg, MSG_CMSG_CLOEXEC);
  while (n < 0 && errno == EINTR);
  if (n != (ssize_t)sizeof byte) return -1;
  for (struct cmsghdr* c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
    if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
    int fd;
    memcpy(&fd, CMSG_DATA(c), sizeof fd);
    AHardwareBuffer* buffer = calloc(1, sizeof *buffer);
    if (!buffer) {
      close(fd);
      return -1;
    }
    buffer->fd = fd;
    *out = buffer;
    return 0;
  }
  return -1;
}

void AHardwareBuffer_release(AHardwareBuffer* buffer) {
  if (!buffer) return;
  if (buffer->fd >= 0) close(buffer->fd);
  free(buffer);
}

// ---- the JNI table setSurface needs to record the app's class ----

static jint fake_get_java_vm(JNIEnv* env, JavaVM** vm) {
  static const struct JNIInvokeInterface_ no_vm;
  static JavaVM no_vm_handle = &no_vm;
  (void)env;
  *vm = &no_vm_handle;
  return JNI_OK;
}
static jclass fake_new_global_ref(JNIEnv* env, jobject object) {
  (void)env;
  return (jclass)object;
}
static jmethodID fake_get_static_method_id(JNIEnv* env, jclass cls, const char* name, const char* signature) {
  (void)env, (void)cls, (void)name, (void)signature;
  return (jmethodID)1;
}
static void fake_exception_clear(JNIEnv* env) { (void)env; }
static void fake_call_static_void_method(JNIEnv* env, jclass cls, jmethodID method, ...) {
  (void)env, (void)cls, (void)method;
}
static const struct JNINativeInterface_ g_jni = {
    .GetJavaVM = fake_get_java_vm,
    .NewGlobalRef = fake_new_global_ref,
    .GetStaticMethodID = fake_get_static_method_id,
    .ExceptionClear = fake_exception_clear,
    .CallStaticVoidMethod = fake_call_static_void_method,
};

// ---- the link's four socket calls and its thread, with failures injected ----

static int g_listen_shim;  // socket() makes the listening socketpair the test drives
static int g_socket_failures;
static int g_bind_failures;
static int g_listen_failures;
static int g_accept_failures;  // EMFILE before a connection is taken
static int g_accept_fatal;     // EBADF, which a listening socket cannot be talked out of
static int g_create_failures;  // pthread_create failures before the listener exists

static int g_listen_fd = -1;   // the library's listening end
static int g_host_fd = -1;     // the test's end of the current listening socketpair

enum { kHostEnds = 8 };
static pthread_mutex_t g_host_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_host_cond = PTHREAD_COND_INITIALIZER;
static int g_host_ends[kHostEnds];
static int g_host_count;

// A socket the library gave up on takes the test's end with it: only live connections stay
// in the queue the test takes from.
static void host_drop(int fd) {
  pthread_mutex_lock(&g_host_lock);
  for (int i = 0; i < g_host_count; ++i) {
    if (g_host_ends[i] != fd) continue;
    memmove(&g_host_ends[i], &g_host_ends[i + 1], (size_t)(g_host_count - i - 1) * sizeof g_host_ends[0]);
    --g_host_count;
    close(fd);
    break;
  }
  pthread_cond_broadcast(&g_host_cond);
  pthread_mutex_unlock(&g_host_lock);
}

static int host_take(int timeout_ms) {
  struct timespec deadline;
  clock_gettime(CLOCK_REALTIME, &deadline);
  deadline.tv_nsec += (long)timeout_ms * 1000000L;
  while (deadline.tv_nsec >= 1000000000L) {
    deadline.tv_nsec -= 1000000000L;
    ++deadline.tv_sec;
  }
  pthread_mutex_lock(&g_host_lock);
  int rc = 0;
  while (g_host_count == 0 && rc != ETIMEDOUT)
    rc = pthread_cond_timedwait(&g_host_cond, &g_host_lock, &deadline);
  int fd = -1;
  if (g_host_count > 0) {
    fd = g_host_ends[0];
    memmove(&g_host_ends[0], &g_host_ends[1], (size_t)(g_host_count - 1) * sizeof g_host_ends[0]);
    --g_host_count;
  }
  pthread_mutex_unlock(&g_host_lock);
  return fd;
}

static pthread_mutex_t g_accept_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_accept_cond = PTHREAD_COND_INITIALIZER;
static int g_accept_calls;

static void accept_note(void) {
  pthread_mutex_lock(&g_accept_lock);
  ++g_accept_calls;
  pthread_cond_broadcast(&g_accept_cond);
  pthread_mutex_unlock(&g_accept_lock);
}

static int accept_calls_reached(int count, int timeout_ms) {
  struct timespec deadline;
  clock_gettime(CLOCK_REALTIME, &deadline);
  deadline.tv_nsec += (long)timeout_ms * 1000000L;
  while (deadline.tv_nsec >= 1000000000L) {
    deadline.tv_nsec -= 1000000000L;
    ++deadline.tv_sec;
  }
  pthread_mutex_lock(&g_accept_lock);
  int rc = 0;
  while (g_accept_calls < count && rc != ETIMEDOUT)
    rc = pthread_cond_timedwait(&g_accept_cond, &g_accept_lock, &deadline);
  const int reached = g_accept_calls >= count;
  pthread_mutex_unlock(&g_accept_lock);
  return reached;
}

static int shim_socket(int domain, int type, int protocol) {
  if (!g_listen_shim) return socket(domain, type, protocol);
  if (g_socket_failures > 0) {
    --g_socket_failures;
    errno = EMFILE;
    return -1;
  }
  int pair[2];
  if (socketpair(AF_UNIX, SOCK_DGRAM, 0, pair) != 0) return -1;
  g_listen_fd = pair[0];
  g_host_fd = pair[1];
  struct timeval timeout = {.tv_sec = 2};
  setsockopt(pair[1], SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
  pthread_mutex_lock(&g_host_lock);
  if (g_host_count < kHostEnds) g_host_ends[g_host_count++] = pair[1];
  pthread_cond_broadcast(&g_host_cond);
  pthread_mutex_unlock(&g_host_lock);
  return pair[0];
}

static int shim_bind(int fd, const struct sockaddr* addr, socklen_t len) {
  if (!g_listen_shim || fd != g_listen_fd) return bind(fd, addr, len);
  if (g_bind_failures > 0) {
    --g_bind_failures;
    const int error = EADDRINUSE;
    host_drop(g_host_fd);
    errno = error;
    return -1;
  }
  return 0;
}

static int shim_listen(int fd, int backlog) {
  if (!g_listen_shim || fd != g_listen_fd) return listen(fd, backlog);
  if (g_listen_failures > 0) {
    --g_listen_failures;
    const int error = ENOBUFS;
    host_drop(g_host_fd);
    errno = error;
    return -1;
  }
  return 0;
}

static int shim_accept4(int fd, struct sockaddr* addr, socklen_t* len, int flags) {
  (void)flags;
  if (!g_listen_shim) return accept(fd, addr, len);
  accept_note();
  if (g_accept_fatal > 0) {
    --g_accept_fatal;
    const int error = EBADF;
    host_drop(g_host_fd);
    errno = error;
    return -1;
  }
  if (g_accept_failures > 0) {
    --g_accept_failures;
    errno = EMFILE;
    return -1;
  }
  return dup(g_listen_fd);
}

static int shim_pthread_create(pthread_t* thread, const pthread_attr_t* attr, void* (*start)(void*), void* arg) {
  if (g_create_failures > 0) {
    --g_create_failures;
    return EAGAIN;
  }
  return pthread_create(thread, attr, start, arg);
}

// Record the listener's backoff requests instead of sleeping: the sequence is the check, and
// the case must stay bounded no matter how many times the listener retries.
static long g_waits_ms[16];
static int g_waits;

static int shim_nanosleep(const struct timespec* request, struct timespec* remaining) {
  (void)remaining;
  const long ms = (long)request->tv_sec * 1000 + request->tv_nsec / 1000000;
  if (g_waits < (int)(sizeof g_waits_ms / sizeof g_waits_ms[0])) g_waits_ms[g_waits++] = ms;
  return 0;
}

#define socket shim_socket
#define bind shim_bind
#define listen shim_listen
#define accept4 shim_accept4
#define pthread_create shim_pthread_create
#define nanosleep shim_nanosleep

#include "../../app/jni/display.c"

// ---- the host's side of the link ----

static void fail(const char* what) {
  fprintf(stderr, "display_listener_test: %s\n", what);
  _exit(1);
}

static int send_handle(int sock, int fd) {
  char byte = 0;
  struct iovec iov = {&byte, sizeof byte};
  _Alignas(struct cmsghdr) char control[CMSG_SPACE(sizeof(int))] = {0};
  struct msghdr msg = {0};
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control;
  msg.msg_controllen = sizeof control;
  struct cmsghdr* c = CMSG_FIRSTHDR(&msg);
  c->cmsg_level = SOL_SOCKET;
  c->cmsg_type = SCM_RIGHTS;
  c->cmsg_len = CMSG_LEN(sizeof(int));
  memcpy(CMSG_DATA(c), &fd, sizeof fd);
  ssize_t n;
  do n = sendmsg(sock, &msg, MSG_NOSIGNAL);
  while (n < 0 && errno == EINTR);
  return n == (ssize_t)sizeof byte;
}

// Reads the connection's opening announcement, sends one buffer and one frame, and waits for
// the frame's release: the whole path that stops when the listener is gone.
static void expect_frame_released(int host) {
  struct DisplayPacket packet;
  int fence = -1;
  if (!display_recv_packet(host, &packet, &fence)) fail("no showing packet");
  if (packet.magic != kDisplayShowing || packet.a != 0 || packet.c != kDisplayVersion) fail("bad showing packet");
  if (fence >= 0) close(fence);

  const uint32_t id = 701;
  struct DisplayPacket buffer = {kDisplayBuffer, id, 0, 1170, 2532};
  if (!display_send_packet(host, &buffer, -1)) fail("buffer packet not sent");
  int fds[2];
  if (pipe(fds) != 0) fail("pipe");
  const int sent = send_handle(host, fds[0]);
  close(fds[0]);
  close(fds[1]);
  if (!sent) fail("buffer handle not sent");

  struct DisplayPacket frame = {kDisplayFrame, id, 0, 61, 0};
  if (!display_send_packet(host, &frame, -1)) fail("frame packet not sent");
  if (!display_recv_packet(host, &packet, &fence)) fail("no release packet");
  if (packet.magic != kDisplayReleased || packet.a != 61 || packet.b != 0) fail("bad release packet");
  if (fence >= 0) close(fence);
}

// ---- one case per kind of failure ----

// One EMFILE before the connection is taken: the link must wait and take the next accept.
static void case_transient_accept(void) {
  g_listen_shim = 1;
  g_accept_failures = 1;
  pthread_t thread;
  if (pthread_create(&thread, NULL, listen_main, NULL) != 0) fail("listener thread not created");
  if (!accept_calls_reached(2, 2000)) fail("listener stopped after one EMFILE");
  if (g_accept_failures != 0) fail("accept failure was not injected");
  const int host = host_take(2000);
  if (host < 0) fail("host connection not accepted after EMFILE");
  expect_frame_released(host);
  _exit(0);
}

// socket, bind and listen each fail once: the listener must come up anyway, not give up.
static void case_startup(void) {
  g_listen_shim = 1;
  g_socket_failures = 1;
  g_bind_failures = 1;
  g_listen_failures = 1;
  pthread_t thread;
  if (pthread_create(&thread, NULL, listen_main, NULL) != 0) fail("listener thread not created");
  if (!accept_calls_reached(1, 3000)) fail("listener gave up on a startup error");
  const int host = host_take(3000);
  if (host < 0) fail("listener gave up on a startup error");
  if (g_socket_failures != 0 || g_bind_failures != 0 || g_listen_failures != 0)
    fail("startup failure was not injected");
  expect_frame_released(host);
  _exit(0);
}

// An accept error that cannot be waited out: the listening socket must be made again, not the
// listener dropped.
static void case_fatal_accept(void) {
  g_listen_shim = 1;
  g_accept_fatal = 1;
  pthread_t thread;
  if (pthread_create(&thread, NULL, listen_main, NULL) != 0) fail("listener thread not created");
  if (!accept_calls_reached(2, 2000)) fail("listener stopped on accept EBADF");
  if (g_accept_fatal != 0) fail("accept EBADF was not injected");
  const int host = host_take(2000);
  if (host < 0) fail("listener did not listen again after EBADF");
  expect_frame_released(host);
  _exit(0);
}

// Repeated fatal accepts: every relisten must keep the delay growing to its 1 s cap and the
// first log, not restart both at 50 ms and one line per iteration.
static void case_fatal_backoff(void) {
  static const long expected[] = {50, 100, 200, 400, 800, 1000, 1000};
  const int failures = (int)(sizeof expected / sizeof expected[0]);
  g_listen_shim = 1;
  g_accept_fatal = failures;
  pthread_t thread;
  if (pthread_create(&thread, NULL, listen_main, NULL) != 0) fail("listener thread not created");
  if (!accept_calls_reached(failures + 1, 2000)) fail("listener did not recover from repeated EBADF");
  if (g_accept_fatal != 0) fail("fatal accept failures not injected");
  if (g_waits != failures) fail("unexpected number of backoff waits");
  for (int i = 0; i < failures; ++i) {
    if (g_waits_ms[i] == expected[i]) continue;
    fprintf(stderr, "display_listener_test: waits");
    for (int j = 0; j < g_waits; ++j) fprintf(stderr, " %ld", g_waits_ms[j]);
    fprintf(stderr, ", logs %d\n", __atomic_load_n(&g_error_logs, __ATOMIC_RELAXED));
    fail("backoff is not the capped 50..1000 sequence");
  }
  if (__atomic_load_n(&g_error_logs, __ATOMIC_RELAXED) != 1)
    fail("repeated fatal accepts logged more than once");
  fprintf(stderr, "display_listener_test: backoff waits");
  for (int i = 0; i < failures; ++i) fprintf(stderr, " %ld", g_waits_ms[i]);
  fprintf(stderr, " ms; logs %d\n", __atomic_load_n(&g_error_logs, __ATOMIC_RELAXED));
  const int host = host_take(2000);
  if (host < 0) fail("no host connection after repeated EBADF");
  expect_frame_released(host);
  _exit(0);
}

// pthread_create fails twice: the next surface must try again instead of the link being
// considered started without a thread.
static void case_thread_create(void) {
  g_listen_shim = 1;
  g_create_failures = 2;
  JNIEnv table = &g_jni;
  for (int i = 0; i < 3; ++i)
    Java_dev_idroid_panel_DisplayLink_setSurface(&table, (jclass)(uintptr_t)1, NULL);
  const int host = host_take(2000);
  if (host < 0) fail("g_started stayed set after pthread_create failed");
  if (g_create_failures != 0) fail("thread creation was not retried");
  expect_frame_released(host);
  _exit(0);
}

int main(void) {
  static const struct {
    const char* name;
    void (*run)(void);
  } cases[] = {
      {"transient accept", case_transient_accept},
      {"startup", case_startup},
      {"fatal accept", case_fatal_accept},
      {"fatal backoff", case_fatal_backoff},
      {"thread create", case_thread_create},
  };
  int failed = 0;
  for (size_t i = 0; i < sizeof cases / sizeof cases[0]; ++i) {
    const pid_t child = fork();
    if (child < 0) {
      perror("display_listener_test: fork");
      return 2;
    }
    if (child == 0) {
      signal(SIGPIPE, SIG_IGN);
      alarm(10);  // a case that cannot finish is a failed case, not a hung test
      cases[i].run();
      _exit(0);
    }
    int status = 0;
    if (waitpid(child, &status, 0) != child) {
      perror("display_listener_test: waitpid");
      return 2;
    }
    if (WIFEXITED(status) && WEXITSTATUS(status) == 0) {
      printf("%s: ok\n", cases[i].name);
    } else {
      printf("%s: FAILED%s\n", cases[i].name, WIFSIGNALED(status) ? " (child died on a signal)" : "");
      failed = 1;
    }
  }
  return failed;
}