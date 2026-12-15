// SPDX-License-Identifier: GPL-3.0-or-later

// Run as a launchd job on a booted system with idroid-dns, configd and
// mDNSResponder. No HTTP connection is made. See docs/architecture.md.
#include <arpa/inet.h>
#include <netdb.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

// Check the bridge separately from the system resolver. AAAA has no records,
// and a label that cannot be forwarded verbatim must receive FORMERR.
static int query(int fd, uint8_t middle, int rcode) {
  uint8_t request[] = {0x12, 0x34, 1, 0, 0, 1, 0, 0, 0, 0, 0, 0,
                       3, 'a', middle, 'b', 0, 0, rcode ? 1 : 28, 0, 1};
  struct sockaddr_in server = {.sin_len = sizeof server, .sin_family = AF_INET, .sin_port = htons(53),
                               .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  if (sendto(fd, request, sizeof request, 0, (struct sockaddr*)&server, sizeof server) != sizeof request)
    return 0;
  struct pollfd ready = {.fd = fd, .events = POLLIN};
  if (poll(&ready, 1, 3000) != 1) return 0;
  uint8_t response[512];
  ssize_t n = recv(fd, response, sizeof response, 0);
  return n == (rcode ? 12 : (ssize_t)sizeof request) && !memcmp(request, response, 2) &&
         (response[2] & 0x80) && (response[3] & 15) == rcode &&
         response[5] == !rcode && !response[6] && !response[7];
}

static int connect_resolver(void) {
  struct sockaddr_un address = {.sun_len = sizeof address, .sun_family = AF_UNIX,
                                .sun_path = "/var/run/mDNSResponder"};
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd >= 0 && connect(fd, (struct sockaddr*)&address, sizeof address)) {
    close(fd);
    return -1;
  }
  return fd;
}

static int closed_status_peer(void) {
  int fd = connect_resolver();
  if (fd < 0) return 0;
  int status[2];
  if (socketpair(AF_UNIX, SOCK_STREAM, 0, status)) {
    close(fd);
    return 0;
  }
  close(status[1]);

  uint32_t request[] = {htonl(1), htonl(1), 0, htonl(1), 0, 0, 0};
  uint8_t payload = 0;
  struct iovec data[] = {{request, sizeof request}, {&payload, sizeof payload}};
  union { struct cmsghdr header; char bytes[CMSG_SPACE(sizeof(int))]; } control = {0};
  struct msghdr message = {.msg_iov = data, .msg_iovlen = 2,
                           .msg_control = control.bytes, .msg_controllen = sizeof control.bytes};
  struct cmsghdr* header = CMSG_FIRSTHDR(&message);
  header->cmsg_len = CMSG_LEN(sizeof(int));
  header->cmsg_level = SOL_SOCKET;
  header->cmsg_type = SCM_RIGHTS;
  memcpy(CMSG_DATA(header), &status[0], sizeof status[0]);
  int ok = sendmsg(fd, &message, 0) == sizeof request + sizeof payload;
  close(status[0]);

  uint32_t next[] = {htonl(1), 0, 0, htonl(1), 0, 0, 0};
  ok = ok && send(fd, next, sizeof next, 0) == sizeof next;
  struct pollfd ready = {.fd = fd, .events = POLLIN};
  uint32_t result = 1;
  ok = ok && poll(&ready, 1, 3000) == 1 &&
       recv(fd, &result, sizeof result, MSG_WAITALL) == sizeof result && result == 0;
  close(fd);
  return ok;
}

int main(int argc, char** argv) {
  const char* name = argc > 1 ? argv[1] : "example.com.";
  setvbuf(stdout, NULL, _IONBF, 0);
  if (argc > 2) sleep((unsigned)atoi(argv[2]));  // allow configd to start after boot
  // Start with libc before any direct query can start the DNS daemon.
  struct addrinfo hints = {.ai_family = AF_INET, .ai_socktype = SOCK_STREAM}, *list = NULL;
  int err = getaddrinfo(name, NULL, &hints, &list);
  if (err || !list) {
    printf("getaddrinfo(%s): %s\nFAILED\n", name, gai_strerror(err));
    return 1;
  }
  char ip[INET_ADDRSTRLEN];
  struct sockaddr_in* addr = (struct sockaddr_in*)list->ai_addr;
  int ok = list->ai_family == AF_INET && addr && addr->sin_addr.s_addr &&
           inet_ntop(AF_INET, &addr->sin_addr, ip, sizeof ip);
  if (ok) printf("getaddrinfo(%s): %s\n", name, ip);
  freeaddrinfo(list);
  if (argc > 3 && !strcmp(argv[3], "closed-status-peer")) {
    ok = ok && closed_status_peer();
    puts(ok ? "closed status peer: connection survived\ndone" :
              "closed status peer: no reply to the next request\nFAILED");
    return !ok;
  }
  int fd = socket(AF_INET, SOCK_DGRAM, 0);
  ok = ok && fd >= 0 && query(fd, 'z', 0) && query(fd, '.', 1) && query(fd, 0, 1) &&
       query(fd, '"', 1) && query(fd, '\\', 1) && query(fd, ' ', 1);
  if (fd >= 0) close(fd);
  puts(ok ? "done" : "FAILED");
  return !ok;
}
