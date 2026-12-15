// SPDX-License-Identifier: GPL-3.0-or-later

// iOS's name lookups through Android's resolver, which uses the active network's DNS
// settings, including Private DNS (net.idroid.resolve4). Two ways in:
// - DNS-SD getaddrinfo requests from Network.framework, on com.apple.dnssd.service;
// - DNS queries from mDNSResponder, which answers libc's getaddrinfo (CFHost, C and C++
//   HTTP clients; issue #210). It asks the servers of iOS's DNS configuration, which configd
//   makes from the network services in its store: this daemon publishes en0's (its address
//   and router as the kernel reports them, as IPConfiguration would after DHCP) with this
//   daemon's own server at 127.0.0.1:53 as its DNS server.
// Also DNS-SD's local socket, /var/run/mDNSResponder (tiann/iDroid#210): libinfo's
// getaddrinfo, gethostbyname and the like, and DNSServiceGetAddrInfo/QueryRecord callers,
// ask there, not over com.apple.dnssd.service. Without it they answered EAI_NONAME for every
// host while NSURLSession worked. Served: connections shared by several requests, record
// queries and address lookups. A records come from the Android resolver; every other type
// has none. The wire format is DNS-SD's documented IPC (dns_sd.h's client library).
// launch_activate_socket's declaration follows the macOS SDK's launch.h.
#include <CoreFoundation/CoreFoundation.h>
#include <arpa/inet.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <sys/un.h>
#include <unistd.h>
#include <xpc/xpc.h>

static void serve_local_socket(void);

extern int launch_activate_socket(const char*, int**, size_t*);
extern xpc_connection_t mach_listener(const char*, dispatch_queue_t, uint64_t)
    __asm__("_xpc_connection_create_mach_service");

static void answer(xpc_connection_t peer, xpc_object_t request);
static int serve_queries(void);
static void publish_service(void);

int main(void) {
  // en0's service names this daemon's server, so only once the server is there.
  if (serve_queries()) publish_service();
  xpc_connection_t listener = mach_listener("com.apple.dnssd.service", NULL, XPC_CONNECTION_MACH_SERVICE_LISTENER);
  xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
    if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) return;
    xpc_connection_set_event_handler(peer, ^(xpc_object_t request) {
      xpc_type_t type = xpc_get_type(request);
      if (type == XPC_TYPE_DICTIONARY) answer(peer, request);
      else if (type == XPC_TYPE_ERROR) xpc_connection_cancel(peer);
    });
    xpc_connection_resume(peer);
  });
  xpc_connection_resume(listener);
  serve_local_socket();
  dispatch_main();
}

static void add_record(xpc_object_t results, const char* name, int type, const void* addr) {
  xpc_object_t rr = xpc_dictionary_create(NULL, NULL, 0);
  xpc_dictionary_set_uint64(rr, "flags", 2);
  xpc_dictionary_set_uint64(rr, "rclass", 1);
  xpc_dictionary_set_uint64(rr, "interface_index", 0);
  xpc_dictionary_set_int64(rr, "error", addr ? 0 : -65554);
  xpc_dictionary_set_data(rr, "rdata", addr ? addr : "", addr ? 4 : 0);
  xpc_dictionary_set_uint64(rr, "rtype", type);
  xpc_dictionary_set_string(rr, "rname", name);
  xpc_dictionary_set_uint64(rr, "rprotocol", 1);
  xpc_array_append_value(results, rr);
  xpc_release(rr);
}

struct LookupQuery {
  char host[256];
  char name[256];
  size_t host_len;
  uint64_t req_id;
  int want_svcb;
};

static void answer(xpc_connection_t peer, xpc_object_t request) {
  const char* command = xpc_dictionary_get_string(request, "command");
  xpc_object_t params = xpc_dictionary_get_value(request, "params");
  const char* host = params && xpc_get_type(params) == XPC_TYPE_DICTIONARY ?
      xpc_dictionary_get_string(params, "hostname") : NULL;
  size_t host_len = host ? strlen(host) : 0;
  int lookup = command && !strcmp(command, "getaddrinfo") && host_len && host_len <= 254;
  xpc_object_t reply = xpc_dictionary_create_reply(request);
  if (reply) {
    xpc_dictionary_set_int64(reply, "error", lookup || (command && !strcmp(command, "stop")) ? 0 : -65544);
    xpc_connection_send_message(peer, reply);
    xpc_release(reply);
  }
  if (!lookup) return;
  // Run the blocking Android resolver query concurrently so one slow lookup does not
  // head-of-line block other DNS requests on the same XPC connection.
  struct LookupQuery q;
  memcpy(q.host, host, host_len + 1);
  snprintf(q.name, sizeof q.name, "%s%s", q.host, q.host[host_len - 1] == '.' ? "" : ".");
  q.host_len = host_len;
  q.req_id = xpc_dictionary_get_uint64(request, "id");
  q.want_svcb = xpc_dictionary_get_value(params, "service_scheme") != NULL;
  xpc_retain(peer);
  dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
    uint32_t addresses[16] = {0};
    size_t len = sizeof addresses;
    if (sysctlbyname("net.idroid.resolve4", addresses, &len, (void*)q.host, q.host_len) || len < 4)
      len = 0;
    xpc_object_t results = xpc_array_create(NULL, 0);
    if (q.want_svcb) add_record(results, q.name, 65, NULL);
    add_record(results, q.name, 28, NULL);
    if (!len) add_record(results, q.name, 1, NULL);
    for (size_t i = 0; i < len / 4; ++i) add_record(results, q.name, 1, &addresses[i]);
    xpc_object_t event = xpc_dictionary_create(NULL, NULL, 0);
    xpc_dictionary_set_uint64(event, "id", q.req_id);
    xpc_dictionary_set_value(event, "results", results);
    xpc_connection_send_message(peer, event);
    xpc_release(results);
    xpc_release(event);
    xpc_release(peer);
  });
}

// --- DNS-SD's local socket ---

enum {
  kIpcVersion = 1,
  kOpConnection = 1,
  kOpQuery = 8,
  kOpAddrInfo = 15,
  kOpCancel = 63,
  kReplyQuery = 68,
  kReplyAddrInfo = 72,
  kErrNoError = 0,
  kErrNoSuchRecord = -65554,
  kErrUnsupported = -65544,
  kFlagAdd = 0x2,
  kTtl = 60,
};

// The 28-byte header: version, length of what follows, IPC flags and operation in network
// order; the client's context (echoed in replies) and a record index as they come.
struct Header {
  uint32_t version, datalen, ipc_flags, op;
  uint8_t context[8];
  uint32_t reg_index;
};
_Static_assert(sizeof(struct Header) == 28, "DNS-SD IPC header");

struct Conn {
  int fd;
  pthread_mutex_t write_lock;
  atomic_int refs;
};

static void conn_release(struct Conn* c) {
  if (atomic_fetch_sub(&c->refs, 1) != 1) return;
  close(c->fd);
  pthread_mutex_destroy(&c->write_lock);
  free(c);
}

// Reads n bytes; a descriptor passed with them (a request's error socket) goes to *passed.
static int read_with_rights(int fd, void* buf, size_t n, int* passed) {
  size_t got = 0;
  while (got < n) {
    struct iovec v = {(char*)buf + got, n - got};
    union { struct cmsghdr h; char b[CMSG_SPACE(4 * sizeof(int))]; } cb;
    struct msghdr m = {0};
    m.msg_iov = &v;
    m.msg_iovlen = 1;
    m.msg_control = cb.b;
    m.msg_controllen = sizeof cb.b;
    ssize_t r = recvmsg(fd, &m, 0);
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) return -1;
    got += (size_t)r;
    for (struct cmsghdr* c = CMSG_FIRSTHDR(&m); c; c = CMSG_NXTHDR(&m, c)) {
      if (c->cmsg_level != SOL_SOCKET || c->cmsg_type != SCM_RIGHTS) continue;
      int* fds = (int*)CMSG_DATA(c);
      size_t k = (c->cmsg_len - CMSG_LEN(0)) / sizeof(int);
      for (size_t i = 0; i < k; ++i) {
        if (*passed < 0) *passed = fds[i];
        else close(fds[i]);
      }
    }
  }
  return 0;
}

static int write_all(int fd, const void* buf, size_t n) {
  size_t put = 0;
  while (put < n) {
    ssize_t w = send(fd, (const char*)buf + put, n - put, MSG_NOSIGNAL);
    if (w < 0 && errno == EINTR) continue;
    if (w <= 0) return -1;
    put += (size_t)w;
  }
  return 0;
}

// The request's result code, on its error socket.
static void send_status(int errsd, int32_t err) {
  uint32_t v = htonl((uint32_t)err);
  write_all(errsd, &v, sizeof v);
}

struct Writer { uint8_t buf[8192]; size_t len; };  // 18 answers of at most 310 bytes
static void put32(struct Writer* w, uint32_t v) { v = htonl(v); memcpy(w->buf + w->len, &v, 4); w->len += 4; }
static void put16(struct Writer* w, uint16_t v) { v = htons(v); memcpy(w->buf + w->len, &v, 2); w->len += 2; }
static void putstr(struct Writer* w, const char* s) { size_t n = strlen(s) + 1; memcpy(w->buf + w->len, s, n); w->len += n; }
static void putbytes(struct Writer* w, const void* p, size_t n) { if (n) memcpy(w->buf + w->len, p, n); w->len += n; }

// One answer (a record, or err with none): flags, interface, error, name, type, class,
// data, TTL, after the header. Several go in one write, so that the client sees that more
// are coming.
static void add_answer(struct Writer* w, uint32_t op, const uint8_t context[8], int32_t err,
                       const char* name, uint16_t type, const void* rdata, uint16_t rdlen) {
  size_t at = w->len;
  w->len += sizeof(struct Header);
  put32(w, err ? 0 : kFlagAdd);
  put32(w, 0);
  put32(w, (uint32_t)err);
  putstr(w, name);
  put16(w, type);
  put16(w, 1);  // IN
  put16(w, rdlen);
  putbytes(w, rdata, rdlen);
  put32(w, kTtl);
  struct Header h = {htonl(kIpcVersion), htonl((uint32_t)(w->len - at - sizeof h)), 0, htonl(op), {0}, 0};
  memcpy(h.context, context, 8);
  memcpy(w->buf + at, &h, sizeof h);
}

struct Lookup {
  struct Conn* conn;
  uint32_t op;
  uint8_t context[8];
  char name[256];  // with its final dot
  size_t host_len;
  uint16_t type;  // a query's record type; 0 for an address lookup
  uint32_t protocols;  // an address lookup's: 1 IPv4, 2 IPv6, 0 both
};

static void* run_lookup(void* arg) {
  struct Lookup* q = arg;
  struct Writer* w = calloc(1, sizeof *w);
  if (!w) {
    conn_release(q->conn);
    free(q);
    return NULL;
  }
  uint32_t addresses[16] = {0};
  size_t len = 0;
  int want_a = q->op == kOpQuery ? q->type == 1 : q->protocols != 2;
  int want_aaaa = q->op == kOpQuery ? q->type == 28 : q->protocols != 1;
  if (want_a) {
    len = sizeof addresses;
    char host[256];
    memcpy(host, q->name, q->host_len);
    host[q->host_len] = 0;
    if (sysctlbyname("net.idroid.resolve4", addresses, &len, host, q->host_len) || len < 4 || !addresses[0]) len = 0;
  }
  uint32_t reply = q->op == kOpQuery ? kReplyQuery : kReplyAddrInfo;
  size_t n = len / 4;
  for (size_t i = 0; i < n; ++i)
    add_answer(w, reply, q->context, kErrNoError, q->name, 1, &addresses[i], 4);
  if (want_a && !n) add_answer(w, reply, q->context, kErrNoSuchRecord, q->name, 1, NULL, 0);
  if (want_aaaa) add_answer(w, reply, q->context, kErrNoSuchRecord, q->name, 28, NULL, 0);
  if (!want_a && !want_aaaa) add_answer(w, reply, q->context, kErrNoSuchRecord, q->name, q->type, NULL, 0);
  pthread_mutex_lock(&q->conn->write_lock);
  write_all(q->conn->fd, w->buf, w->len);
  pthread_mutex_unlock(&q->conn->write_lock);
  free(w);
  conn_release(q->conn);
  free(q);
  return NULL;
}

static uint32_t get32(const uint8_t** p, const uint8_t* end, int* bad) {
  if (end - *p < 4) { *bad = 1; return 0; }
  uint32_t v;
  memcpy(&v, *p, 4);
  *p += 4;
  return ntohl(v);
}
static uint16_t get16(const uint8_t** p, const uint8_t* end, int* bad) {
  if (end - *p < 2) { *bad = 1; return 0; }
  uint16_t v;
  memcpy(&v, *p, 2);
  *p += 2;
  return ntohs(v);
}
static const char* getstr(const uint8_t** p, const uint8_t* end, int* bad) {
  const uint8_t* z = memchr(*p, 0, (size_t)(end - *p));
  if (!z) { *bad = 1; return ""; }
  const char* s = (const char*)*p;
  *p = z + 1;
  return s;
}

// One client connection: requests in turn, answers from threads of their own.
static void* serve_conn(void* arg) {
  struct Conn* c = arg;
  int shared = 0;  // a connection request came: later requests carry their own error sockets
  uint8_t* data = malloc(65536);
  for (; data;) {
    struct Header h;
    int passed = -1;
    if (read_with_rights(c->fd, &h, sizeof h, &passed)) break;
    uint32_t version = ntohl(h.version), datalen = ntohl(h.datalen), op = ntohl(h.op);
    if (version != kIpcVersion || datalen > 65536 ||
        (datalen && read_with_rights(c->fd, data, datalen, &passed))) {
      if (passed >= 0) close(passed);
      break;
    }
    const uint8_t* p = data, *end = data + datalen;
    int bad = 0;
    int errsd = passed >= 0 ? passed : c->fd;
    if (op == kOpCancel) {  // answers are sent at once: nothing is left to stop
      if (passed >= 0) close(passed);
      continue;
    }
    if (op == kOpConnection) {
      shared = 1;
      send_status(errsd, kErrNoError);
      if (passed >= 0) close(passed);
      continue;
    }
    if (shared) getstr(&p, end, &bad);  // the error socket's old path: empty
    struct Lookup q = {0};
    q.op = op;
    memcpy(q.context, h.context, 8);
    int32_t status = kErrNoError;
    const char* name = "";
    if (op == kOpQuery) {
      get32(&p, end, &bad);  // flags
      get32(&p, end, &bad);  // interface
      name = getstr(&p, end, &bad);
      q.type = get16(&p, end, &bad);
      get16(&p, end, &bad);  // class
    } else if (op == kOpAddrInfo) {
      get32(&p, end, &bad);  // flags
      get32(&p, end, &bad);  // interface
      q.protocols = get32(&p, end, &bad) & 3;
      name = getstr(&p, end, &bad);
    } else {
      status = kErrUnsupported;
    }
    q.host_len = strlen(name);
    while (q.host_len && name[q.host_len - 1] == '.') q.host_len--;
    if (!status && (bad || !q.host_len || q.host_len > 253)) status = -65540;  // BadParam
    send_status(errsd, status);
    if (passed >= 0) close(passed);
    if (status) continue;
    snprintf(q.name, sizeof q.name, "%.*s.", (int)q.host_len, name);
    struct Lookup* job = malloc(sizeof *job);
    if (!job) continue;
    *job = q;
    job->conn = c;
    atomic_fetch_add(&c->refs, 1);
    pthread_t t;
    if (pthread_create(&t, NULL, run_lookup, job) == 0) {
      pthread_detach(t);
    } else {
      conn_release(c);
      free(job);
    }
  }
  free(data);
  shutdown(c->fd, SHUT_RD);
  conn_release(c);
  return NULL;
}

static void* accept_loop(void* arg) {
  int listener = (int)(intptr_t)arg;
  for (;;) {
    int fd = accept(listener, NULL, NULL);
    if (fd < 0) {
      if (errno == EINTR || errno == ECONNABORTED) continue;
      fprintf(stderr, "idroid-dns: accept: %s\n", strerror(errno));
      sleep(1);
      continue;
    }
    struct Conn* c = calloc(1, sizeof *c);
    if (!c) { close(fd); continue; }
    c->fd = fd;
    pthread_mutex_init(&c->write_lock, NULL);
    atomic_init(&c->refs, 1);
    pthread_t t;
    if (pthread_create(&t, NULL, serve_conn, c) == 0) pthread_detach(t);
    else conn_release(c);
  }
  return NULL;
}

static int open_local_socket(void) {
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  struct sockaddr_un a = {0};
  a.sun_len = sizeof a;
  a.sun_family = AF_UNIX;
  strlcpy(a.sun_path, "/var/run/mDNSResponder", sizeof a.sun_path);
  if (fd < 0 || bind(fd, (struct sockaddr*)&a, sizeof a) || listen(fd, 64)) {
    fprintf(stderr, "idroid-dns: no local socket: %s\n", strerror(errno));
    if (fd >= 0) close(fd);
    return -1;
  }
  return fd;
}

static void start_accept_loop(int fd) {
  pthread_t thread;
  int error = pthread_create(&thread, NULL, accept_loop, (void*)(intptr_t)fd);
  if (error) {
    fprintf(stderr, "idroid-dns: accept thread: %s\n", strerror(error));
    close(fd);
  } else {
    pthread_detach(thread);
  }
}

static void serve_local_socket(void) {
  int* listeners = NULL;
  size_t count = 0;
  int error = launch_activate_socket("Listeners", &listeners, &count);
  if (!error) {
    for (size_t i = 0; i < count; ++i) start_accept_loop(listeners[i]);
    free(listeners);
  } else if (error == ENOENT || error == ESRCH) {
    int fd = open_local_socket();
    if (fd >= 0) start_accept_loop(fd);
  } else {
    fprintf(stderr, "idroid-dns: cannot activate local socket: %s\n", strerror(error));
  }
}

// DNS queries (RFC 1035) on 127.0.0.1:53, for mDNSResponder: an A question is answered from
// Android's resolver, any other with no records (IPv4 only, as Network.framework's answers).
// The kernel keeps the port to iDroid (a local socket in the app's own directory).
enum { kDnsHeader = 12, kDnsMax = 512, kDnsTtl = 60 };

struct Query {
  int fd;
  struct sockaddr_storage from;
  socklen_t from_len;
  size_t len;
  uint8_t packet[kDnsMax + 1];  // distinguish an oversized datagram from an exact fit
};

static void reply(struct Query* q) {
  const uint8_t* p = q->packet;
  uint8_t out[kDnsMax];
  // The question: one, its name in labels (never compressed in a question).
  int rcode = 0, qend = 0, count = 0;
  char name[256];  // as Android's resolver takes it: absolute, with its last dot
  size_t at = kDnsHeader, name_len = 0;
  if (q->len < kDnsHeader || (p[2] & 0x80)) return;  // not a query
  if ((p[2] & 0x78) || p[4] || p[5] != 1) rcode = (p[2] & 0x78) ? 4 : 1;  // NOTIMP / FORMERR
  while (!rcode && at < q->len && p[at]) {
    size_t label = p[at++];
    if (label > 63 || at + label > q->len || at + label - kDnsHeader > 254) {
      rcode = 1;
      break;
    }
    // Preserve label boundaries in the dotted C string and pass only bytes
    // that Android's dnsproxyd command parser will leave alone.
    for (size_t i = 0; i < label; ++i) {
      uint8_t c = p[at + i];
      if (c <= ' ' || c == '.' || c == '"' || c == '\\') { rcode = 1; break; }
    }
    if (rcode) break;
    if (name_len) name[name_len++] = '.';
    memcpy(name + name_len, p + at, label);
    name_len += label;
    at += label;
  }
  if (!rcode && at + 5 > q->len) rcode = 1;
  if (!rcode && name_len) name[name_len++] = '.';  // the root label: no search domains
  if (!rcode) qend = (int)(at + 5);
  memcpy(out, p, rcode ? kDnsHeader : (size_t)qend);
  out[2] = 0x80 | (p[2] & 0x79);  // a response, the query's opcode and RD
  out[3] = 0x80 | rcode;          // RA
  out[4] = 0;
  out[5] = rcode ? 0 : 1;
  memset(out + 6, 0, 6);
  size_t len = rcode ? kDnsHeader : (size_t)qend;
  uint16_t type = rcode ? 0 : (uint16_t)(p[at + 1] << 8 | p[at + 2]);
  uint16_t qclass = rcode ? 0 : (uint16_t)(p[at + 3] << 8 | p[at + 4]);
  if (!rcode && type == 1 && qclass == 1 && name_len) {
    uint32_t addresses[16];
    size_t size = sizeof addresses;
    name[name_len] = 0;
    if (sysctlbyname("net.idroid.resolve4", addresses, &size, name, name_len)) size = 0;
    for (size_t i = 0; i < size / 4 && len + 16 <= sizeof out; ++i, ++count) {
      // The name is the question's (a pointer to offset 12), class IN, a minute.
      const uint8_t rr[12] = {0xc0, kDnsHeader, 0, 1, 0, 1, 0, 0, 0, kDnsTtl, 0, 4};
      memcpy(out + len, rr, sizeof rr);
      memcpy(out + len + sizeof rr, &addresses[i], 4);
      len += 16;
    }
  }
  out[7] = (uint8_t)count;
  sendto(q->fd, out, len, 0, (struct sockaddr*)&q->from, q->from_len);
}

// 1 where the server is listening.
static int serve_queries(void) {
  int fd = socket(AF_INET, SOCK_DGRAM, 0);
  struct sockaddr_in addr = {.sin_len = sizeof addr, .sin_family = AF_INET, .sin_port = htons(53),
                             .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
  if (fd < 0 || bind(fd, (struct sockaddr*)&addr, sizeof addr) != 0) {
    fprintf(stderr, "idroid-dns: no server at 127.0.0.1:53: %s\n", strerror(errno));
    if (fd >= 0) close(fd);
    return 0;
  }
  int flags = fcntl(fd, F_GETFL);
  if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
    fprintf(stderr, "idroid-dns: cannot make UDP socket nonblocking: %s\n", strerror(errno));
    close(fd);
    return 0;
  }
  dispatch_source_t source =
      dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, dispatch_queue_create("dev.idroid.dns.udp", NULL));
  dispatch_source_set_event_handler(source, ^{
    for (;;) {
      struct Query* q = malloc(sizeof *q);
      if (!q) return;
      q->fd = fd;
      q->from_len = sizeof q->from;
      ssize_t n = recvfrom(fd, q->packet, sizeof q->packet, 0, (struct sockaddr*)&q->from, &q->from_len);
      if (n <= 0 || n > kDnsMax) {
        int error = errno;
        free(q);
        if (n >= 0 || error == EINTR) continue;
        return;
      }
      q->len = (size_t)n;
      // Android's resolver blocks: each query on its own, as the DNS-SD requests are.
      dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        reply(q);
        free(q);
      });
    }
  });
  dispatch_resume(source);
  return 1;
}

// en0's service in configd's store: State:/Network/Service/<id>/IPv4 and DNS. IPMonitor
// makes a service with an address and router primary. A direct link gets a supplemental
// resolver instead. Looked at again every few seconds, as nothing
// tells this daemon when Android's network changes; published again when it has, or when the
// store has lost it (configd started again).
//
// The iOS SDK marks configd's store unavailable (it is the system's own interface there) and
// has no <net/route.h>, so the store's functions, its key and property names, and the routing
// messages' layout are declared here: the names as SystemConfiguration exports them and its
// schema spells them, the layout as Darwin's routing sysctl writes it (struct rt_msghdr in
// XNU's bsd/net/route.h).
typedef const struct __SCDynamicStore* SCDynamicStoreRef;
extern SCDynamicStoreRef store_create(CFAllocatorRef, CFStringRef, void*, void*) __asm__("_SCDynamicStoreCreate");
extern Boolean store_set(SCDynamicStoreRef, CFDictionaryRef, CFArrayRef, CFArrayRef)
    __asm__("_SCDynamicStoreSetMultiple");
extern CFPropertyListRef store_copy(SCDynamicStoreRef, CFStringRef) __asm__("_SCDynamicStoreCopyValue");
extern int sc_error(void) __asm__("_SCError");
extern const char* sc_error_string(int) __asm__("_SCErrorString");

#define SERVICE_KEY "State:/Network/Service/dev.idroid.en0/"
enum { kRecheckSeconds = 10 };

enum { kNetRtFlags = 2, kRtfGateway = 0x2, kRtaxDst = 0, kRtaxGateway = 1, kRtaxMax = 8 };
struct RouteMessage {
  uint16_t msglen;
  uint8_t version, type;
  uint16_t index;
  int32_t flags, addrs, pid, seq, error, use;
  uint32_t inits;
  uint32_t metrics[14];
};
_Static_assert(sizeof(struct RouteMessage) == 92, "struct rt_msghdr");

struct Lease {
  struct in_addr addr, mask, router;
};

// 1 for a complete lease, 0 for no service. A failed snapshot (-1) must not
// withdraw the working resolver while a link change is still being observed.
static int read_lease(struct Lease* lease) {
  memset(lease, 0, sizeof *lease);
  struct ifaddrs* list = NULL;
  if (getifaddrs(&list) != 0) return -1;
  for (struct ifaddrs* i = list; i; i = i->ifa_next) {
    if (strcmp(i->ifa_name, "en0") || !i->ifa_addr || i->ifa_addr->sa_family != AF_INET) continue;
    lease->addr = ((struct sockaddr_in*)i->ifa_addr)->sin_addr;
    if (i->ifa_netmask) lease->mask = ((struct sockaddr_in*)i->ifa_netmask)->sin_addr;
    break;
  }
  freeifaddrs(list);
  if (!lease->addr.s_addr) return 0;
  unsigned index = if_nametoindex("en0");
  int mib[6] = {CTL_NET, PF_ROUTE, 0, AF_INET, kNetRtFlags, kRtfGateway};
  size_t size = 0;
  if (!index || sysctl(mib, 6, NULL, &size, NULL, 0) != 0) return -1;
  if (!size) return 1;
  char* table = malloc(size);
  if (!table || sysctl(mib, 6, table, &size, NULL, 0) != 0) {
    free(table);
    return -1;
  }
  // Each message: its header, then its addresses in RTA_ bit order, each rounded up to 4 bytes.
  for (char* at = table; at + sizeof(struct RouteMessage) <= table + size;) {
    struct RouteMessage* rtm = (struct RouteMessage*)at;
    if (rtm->msglen < sizeof *rtm || at + rtm->msglen > table + size) break;
    char* end = at + rtm->msglen;
    struct sockaddr* found[kRtaxMax] = {0};
    char* sa = (char*)(rtm + 1);
    for (int bit = 0; bit < kRtaxMax && sa + 2 <= end; ++bit) {
      if (!(rtm->addrs & (1 << bit))) continue;
      size_t sa_len = (uint8_t)sa[0];
      if (sa + (sa_len ? sa_len : 4) > end) break;
      found[bit] = (struct sockaddr*)sa;
      sa += sa_len ? ((sa_len + 3) & ~(size_t)3) : 4;
    }
    struct sockaddr* dst = found[kRtaxDst];
    struct sockaddr* gw = found[kRtaxGateway];
    if (rtm->index == index && dst && dst->sa_family == AF_INET && dst->sa_len >= 8 && gw &&
        gw->sa_family == AF_INET && gw->sa_len >= 8 && !((struct sockaddr_in*)dst)->sin_addr.s_addr) {
      lease->router = ((struct sockaddr_in*)gw)->sin_addr;
      break;
    }
    at = end;
  }
  free(table);
  return 1;
}

static CFArrayRef one_address(struct in_addr addr) {
  char text[INET_ADDRSTRLEN];
  inet_ntop(AF_INET, &addr, text, sizeof text);
  CFStringRef s = CFStringCreateWithCString(NULL, text, kCFStringEncodingUTF8);
  CFArrayRef array = CFArrayCreate(NULL, (const void**)&s, 1, &kCFTypeArrayCallBacks);
  CFRelease(s);
  return array;
}

static CFDictionaryRef dictionary(const void** keys, const void** values, CFIndex count) {
  return CFDictionaryCreate(NULL, keys, values, count, &kCFTypeDictionaryKeyCallBacks,
                            &kCFTypeDictionaryValueCallBacks);
}

// Sets en0's service (lease) or takes it away (NULL); 1 where the store took the change.
static int publish(SCDynamicStoreRef store, const struct Lease* lease) {
  CFStringRef ipv4_key = CFSTR(SERVICE_KEY "IPv4"), dns_key = CFSTR(SERVICE_KEY "DNS");
  Boolean done;
  if (!lease) {
    const void* keys[] = {ipv4_key, dns_key};
    CFArrayRef gone = CFArrayCreate(NULL, keys, 2, &kCFTypeArrayCallBacks);
    done = store_set(store, NULL, gone, NULL);
    CFRelease(gone);
  } else {
    CFArrayRef addresses = one_address(lease->addr), masks = one_address(lease->mask),
               router = one_address(lease->router), servers = one_address((struct in_addr){htonl(INADDR_LOOPBACK)});
    const void* ipv4_keys[] = {CFSTR("Addresses"), CFSTR("SubnetMasks"), CFSTR("InterfaceName"), CFSTR("Router")};
    const void* ipv4_values[] = {addresses, masks, CFSTR("en0"), CFArrayGetValueAtIndex(router, 0)};
    // Direct links have no router for IPMonitor to elect as primary. Ask
    // configd for a supplemental resolver matching the root domain instead.
    const void* root = CFSTR("");
    CFArrayRef domains = CFArrayCreate(NULL, &root, 1, &kCFTypeArrayCallBacks);
    const void* dns_keys[] = {CFSTR("ServerAddresses"), CFSTR("SupplementalMatchDomains")};
    const void* dns_values[] = {servers, domains};
    CFDictionaryRef ipv4 = dictionary(ipv4_keys, ipv4_values, lease->router.s_addr ? 4 : 3);
    CFDictionaryRef dns = dictionary(dns_keys, dns_values, lease->router.s_addr ? 1 : 2);
    CFRelease(domains);
    const void* keys[] = {ipv4_key, dns_key};
    const void* values[] = {ipv4, dns};
    CFDictionaryRef both = dictionary(keys, values, 2);
    done = store_set(store, both, NULL, NULL);
    CFRelease(both);
    CFRelease(dns);
    CFRelease(ipv4);
    CFRelease(servers);
    CFRelease(router);
    CFRelease(masks);
    CFRelease(addresses);
  }
  if (!done) fprintf(stderr, "idroid-dns: cannot publish en0's service: %s\n", sc_error_string(sc_error()));
  return done;
}

// Whether the store still has en0's service (it has none after configd starts again).
static int still_published(SCDynamicStoreRef store) {
  CFPropertyListRef dns = store_copy(store, CFSTR(SERVICE_KEY "DNS"));
  if (!dns) return 0;
  CFRelease(dns);
  CFPropertyListRef ipv4 = store_copy(store, CFSTR(SERVICE_KEY "IPv4"));
  if (!ipv4) return 0;
  CFRelease(ipv4);
  return 1;
}

static void publish_service(void) {
  dispatch_queue_t queue = dispatch_queue_create("dev.idroid.dns.service", NULL);
  dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
  // The session is the timer's: one that failed (configd gone, or back without it) is let go,
  // and the next look opens another and publishes again.
  __block SCDynamicStoreRef store = NULL;
  __block struct Lease last;
  __block int have = -1;  // what the store has: -1 unknown, 0 nothing, 1 the lease in last
  dispatch_source_set_event_handler(timer, ^{
    if (!store && !(store = store_create(NULL, CFSTR("dev.idroid.dns"), NULL, NULL))) {
      fprintf(stderr, "idroid-dns: no configd store: %s\n", sc_error_string(sc_error()));
      return;
    }
    struct Lease now;
    int up = read_lease(&now);
    if (up < 0) return;
    if (up == have && (!up || (!memcmp(&now, &last, sizeof now) && still_published(store)))) return;
    // Remembered only once the store has it, so a refused change is made again next time.
    if (!publish(store, up ? &now : NULL)) {
      CFRelease(store);
      store = NULL;
      have = -1;
      return;
    }
    last = now;
    have = up;
  });
  dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 0), kRecheckSeconds * NSEC_PER_SEC,
                            NSEC_PER_SEC);
  dispatch_resume(timer);
}
