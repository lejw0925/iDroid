// SPDX-License-Identifier: GPL-3.0-or-later
#define _GNU_SOURCE
#include <android/surface_control.h>
#include <assert.h>
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <time.h>

static int64_t now_ns, waited_until;
static unsigned waits;
static uintptr_t committed_ticket;

static int test_clock(clockid_t clock, struct timespec* ts) {
    assert(clock == CLOCK_MONOTONIC);
    *ts = (struct timespec){now_ns / 1000000000, now_ns % 1000000000};
    return 0;
}

static int test_wait(pthread_cond_t* cond, pthread_mutex_t* mutex, const struct timespec* until) {
    (void)cond;
    (void)mutex;
    ++waits;
    waited_until = until->tv_sec * INT64_C(1000000000) + until->tv_nsec;
    now_ns = waited_until;
    return ETIMEDOUT;
}

static void test_commit(ASurfaceTransaction* transaction, void* ticket, ASurfaceTransaction_OnCommit callback) {
    (void)transaction;
    (void)callback;
    committed_ticket = (uintptr_t)ticket;
}

#define clock_gettime test_clock
#define pthread_cond_timedwait_monotonic_np test_wait
#define dlsym(...) NULL
#define ASurfaceTransaction_create() ((ASurfaceTransaction*)(uintptr_t)1)
#define ASurfaceTransaction_delete(...) ((void)0)
#define ASurfaceTransaction_apply(...) ((void)0)
#define ASurfaceTransaction_setBuffer(...) ((void)0)
#define ASurfaceTransaction_setBufferDataSpace(...) ((void)0)
#define ASurfaceTransaction_setBufferTransparency(...) ((void)0)
#define ASurfaceTransaction_setGeometry(...) ((void)0)
#define ASurfaceTransaction_setVisibility(...) ((void)0)
#define ASurfaceTransaction_setBufferAlpha(...) ((void)0)
#define ASurfaceTransaction_setZOrder(...) ((void)0)
#define ASurfaceTransaction_setOnComplete(...) ((void)0)
#define ASurfaceControl_release(...) ((void)0)
#include "../../app/jni/display.c"

static const int64_t period = 8333333;

static void begin_frame(int64_t interaction) {
    pace(0, 0, 0);
    now_ns = 1000000000;
    waits = 0;
    waited_until = 0;
    g_on_commit = test_commit;
    static struct Layer layer;
    g_layer = &layer;
    g_on_screen = 1;
    pace(period, interaction, 1);
    apply((AHardwareBuffer*)(uintptr_t)1, 1170, 2532, -1, 1, 0);
    assert(g_pending == committed_ticket && g_pending != 0);
}

int main(void) {
    begin_frame(100000000);
    now_ns += 20000000;
    assert(!superseded(-1));
    assert(waits == 0 && "a slow next frame must not start a new commit wait");
    assert(!g_pending);

    begin_frame(100000000);
    now_ns += 2000000;
    assert(!superseded(-1));
    assert(waits == 1 && waited_until == 1008333333);
    assert(!superseded(-1) && waits == 1);

    begin_frame(3000000);
    now_ns += 1000000;
    assert(!superseded(-1));
    assert(waits == 1 && waited_until == 1003000000);
    assert(!g_pace_end);

    begin_frame(100000000);
    now_ns += 6000000;
    pace(period, 100000000, 1);
    assert(g_pending == committed_ticket);
    pace(period, 100000000, 0);
    assert(g_pending == committed_ticket);
    assert(!superseded(-1));
    assert(waits == 1 && waited_until == 1008333333);
    assert(!superseded(-1) && waits == 1);

    begin_frame(100000000);
    uintptr_t old = committed_ticket;
    now_ns += 1000000;
    apply((AHardwareBuffer*)(uintptr_t)1, 1170, 2532, -1, 2, 0);
    assert(committed_ticket != old);
    on_commit((void*)old, NULL);
    assert(g_pending == committed_ticket);
    on_commit((void*)committed_ticket, NULL);
    assert(!superseded(-1) && waits == 0);

    begin_frame(100000000);
    pace(0, 0, 0);
    assert(!g_pending && !superseded(-1) && waits == 0);

    int pair[2];
    assert(!socketpair(AF_UNIX, SOCK_SEQPACKET, 0, pair));
    begin_frame(100000000);
    struct DisplayPacket packet = {.magic = kDisplayFrame};
    assert(send(pair[0], &packet, sizeof packet, 0) == sizeof packet);
    now_ns += 20000000;
    assert(superseded(pair[1]) && waits == 0);
    struct DisplayPacket received;
    assert(recv(pair[1], &received, sizeof received, 0) == sizeof received);
    assert(received.magic == kDisplayFrame);
    assert(!superseded(pair[1]));
    packet.magic = kDisplayBuffer;
    assert(send(pair[0], &packet, sizeof packet, 0) == sizeof packet);
    assert(!superseded(pair[1]));
    close(pair[0]);
    close(pair[1]);
    puts("displaypacetest: passed");
    return 0;
}
