// SPDX-License-Identifier: GPL-3.0-or-later

// The display link: the panel's pictures as the buffers the GPU drew them into, handed to the
// program that shows them with no copy. The GPU's host process draws each presented frame into
// an AHardwareBuffer (a Vulkan swapchain image) and sends the buffer's handle; the Android app
// gives it to SurfaceFlinger as its panel layer's buffer and says when it is off the screen, so
// the swapchain takes it back.
//
// A SOCK_SEQPACKET unix socket the app listens on, in the abstract namespace (IDROID_DISPLAY_LINK_NAME):
// one message a packet, 32-bit little-endian words. An app and a host of different users (a
// host run from adb's shell) cannot connect to each other; then a relay of the app's user
// carries the packets and their file descriptors between them (tools/display-relay.c).
//
// Host to app:
//   a buffer:  'IDBF', id low, id high, width, height. The next packet is the buffer's handle,
//              as AHardwareBuffer_sendHandleToUnixSocket writes it. Sent once a buffer, before
//              its first frame.
//   a frame:   'IDFR', id low, id high, sequence, flags. Bit 0 says the packet carries an
//              acquire fence. Bit 1 says this host accepts release fences and retains frames
//              until they are released even if the app's layer goes away.
//              Buffer id 0 (no buffer has it), sequence 0, flags 0: the GPU's layer hides, so
//              the panel link's pictures under it show, until the next frame. The frame on the
//              layer stays there and is released as before. (An app before this finds no
//              buffer 0 and answers a release of sequence 0, which no frame has.)
// App to host:
//   released:  'IDRL', sequence, flags. Bit 0 says exactly one release fence is attached.
//              With flags 0 the frame is already safe to reuse. A mismatched packet never
//              releases the frame.
//   showing:   'IDSH', 1 or 0, supports release fences (1 or 0). Sent at connection and at
//              each surface change. The next word is the protocol version. Version 1 apps
//              mark attached release fences and acknowledge only after release. A host that
//              requires version 1 uses the copied panel link with older apps.
//
// Plain C, so the app's native side, the relay and the host all include it.
#pragma once
#include <errno.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#define IDROID_DISPLAY_LINK_NAME "idroid-display"

enum {
  kDisplayBuffer = 0x46424449,    // 'IDBF'
  kDisplayFrame = 0x52464449,     // 'IDFR'
  kDisplayReleased = 0x4c524449,  // 'IDRL'
  kDisplayShowing = 0x48534449,   // 'IDSH'
};

enum {
  kDisplayAcquireFence = 1u << 0,
  kDisplayReleaseFences = 1u << 1,
  kDisplayReleaseFence = 1u << 0,
};

enum { kDisplayVersion = 1 };

struct DisplayPacket {
  uint32_t magic;
  uint32_t a, b, c, d;  // as the message's kind says, in its order
};

// The optional fence travels with a packet as SCM_RIGHTS. send keeps ownership of
// the caller's descriptor; receive hands ownership to the caller.
static inline int display_send_packet(int sock, struct DisplayPacket* packet, int fence) {
  struct iovec iov = {packet, sizeof *packet};
  struct msghdr msg;
  memset(&msg, 0, sizeof msg);
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  union {
    struct cmsghdr align;
    char data[CMSG_SPACE(sizeof(int))];
  } control;
  if (fence >= 0) {
    memset(&control, 0, sizeof control);
    msg.msg_control = control.data;
    msg.msg_controllen = sizeof control.data;
    struct cmsghdr* c = CMSG_FIRSTHDR(&msg);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(sizeof(int));
    memcpy(CMSG_DATA(c), &fence, sizeof fence);
  }
  ssize_t n;
  do n = sendmsg(sock, &msg, MSG_NOSIGNAL);
  while (n < 0 && errno == EINTR);
  return n == (ssize_t)sizeof *packet;
}

static inline int display_recv_packet(int sock, struct DisplayPacket* packet, int* fence) {
  struct iovec iov = {packet, sizeof *packet};
  struct msghdr msg;
  memset(&msg, 0, sizeof msg);
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  union {
    struct cmsghdr align;
    char data[CMSG_SPACE(sizeof(int) * 4)];
  } control;
  msg.msg_control = control.data;
  msg.msg_controllen = sizeof control.data;
  *fence = -1;
  ssize_t n;
  do n = recvmsg(sock, &msg, MSG_CMSG_CLOEXEC);
  while (n < 0 && errno == EINTR);
  if (n < 0) return 0;
  size_t descriptors = 0;
  for (struct cmsghdr* c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
    if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
    size_t count = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
    descriptors += count;
    for (size_t i = 0; i < count; ++i) {
      int received;
      memcpy(&received, CMSG_DATA(c) + i * sizeof(int), sizeof received);
      if (*fence < 0) *fence = received;
      else close(received);
    }
  }
  if (n == (ssize_t)sizeof *packet && !(msg.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) && descriptors <= 1)
    return 1;
  if (*fence >= 0) close(*fence);
  *fence = -1;
  return 0;
}
