/* lyric_tls.c — native-target TCP socket + TLS transport seam for the
 * sans-IO Std.HttpEngine (docs/61 §7, D128 decision 10; epic #5874 phase 5,
 * issue #5890).
 *
 * TWO layers:
 *   * lyric_sock_* — a blocking POSIX socket transport (connect / listen /
 *     accept / read / write / close).  No OpenSSL dependency; always
 *     available.
 *   * lyric_tls_* — a narrow TLS seam over OpenSSL 3.x, loaded DYNAMICALLY
 *     with dlopen/dlsym on first use.  lyric_rt.a therefore has NO link-time
 *     dependency on libssl/libcrypto: a native binary that never opens a TLS
 *     connection never loads OpenSSL, and the seam can be re-pointed at
 *     mbedTLS (static/musl builds) by swapping THIS FILE alone — no Lyric
 *     code changes (the swappable-seam intent of D128 decision 10).
 *
 * The OpenSSL symbols are declared here as a hand-rolled function-pointer
 * table over opaque struct pointers, so this translation unit compiles with
 * ZERO OpenSSL build-time dependency (no openssl headers needed) — the
 * runtime archive builds on a box without libssl-dev.  Only the 3.x ABI is
 * targeted (D128 decision 10).
 *
 * All handles are RAW malloc'd resources, freed explicitly (the
 * lyric_process_* op discipline), NOT ARC objects.  The _kernel_native/
 * Lyric twin wraps each in an opaque type whose destructor calls the
 * matching free — that is where docs/61 §7 item 4's ARC-managed lifetime
 * lives.
 */
#if defined(__linux__)
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
/* pipe2(2) is a Linux extension, not POSIX -- glibc gates its unistd.h
 * declaration on _GNU_SOURCE specifically (_DEFAULT_SOURCE alone does not
 * expose it), needed by lyric_sock_wake_pipe_new below (issue #6806). */
#define _GNU_SOURCE
#endif

#include "lyric_rt.h"

#include <dlfcn.h>
#include <errno.h>
#include <netdb.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

/* ── Thread-local last-error diagnostics ──────────────────────────────── */

static _Thread_local char g_err[256];

/* The raw errno from the most recent lyric_sock_accept() failure on this
 * thread (issue #6805) -- see lyric_sock_accept_errno/
 * lyric_sock_accept_error_class in lyric_rt.h. */
static _Thread_local int32_t g_sock_accept_errno;

/* The OpenSSL load happens once on whichever thread first touches TLS, and
 * its failure reason must be visible to EVERY caller thread — not just the
 * one that ran the load.  So the load failure is captured in this
 * NON-thread-local buffer (written once under pthread_once, then read-only)
 * and copied into the calling thread's `g_err` on demand by `tls_ready`
 * (#6115). */
static char g_load_err[256];

static void sock_set_options(int fd);
static void set_err(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(g_err, sizeof(g_err), fmt, ap);
    va_end(ap);
}

static void set_load_err(const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(g_load_err, sizeof(g_load_err), fmt, ap);
    va_end(ap);
}

int32_t lyric_tls_last_error(char* out, int32_t out_cap) {
    if (!out || out_cap <= 0) return 0;
    size_t n = strlen(g_err);
    if (n > (size_t)(out_cap - 1)) n = (size_t)(out_cap - 1);
    memcpy(out, g_err, n);
    out[n] = '\0';
    return (int32_t)n;
}

/* ── POSIX socket transport (no OpenSSL) ──────────────────────────────── */

int32_t lyric_sock_close(int32_t fd) {
    if (fd < 0) return 0;
    /* close(2) is not retried on EINTR: the fd is released regardless on
     * Linux/macOS, so retrying risks closing an unrelated reused fd — the
     * same reasoning lyric_file_close documents. */
    return close(fd) == 0 ? 0 : -1;
}

int32_t lyric_sock_shutdown(int32_t fd, int32_t how) {
    return shutdown(fd, how) == 0 ? 0 : -1;
}

LyricString* lyric_sock_peer_string(int32_t fd) {
    struct sockaddr_storage ss;
    socklen_t len = (socklen_t)sizeof ss;
    char ip[INET6_ADDRSTRLEN];
    char out[INET6_ADDRSTRLEN + 16];
    if (fd < 0 || getpeername(fd, (struct sockaddr*)&ss, &len) != 0) {
        return lyric_string_from_literal((const uint8_t*)"", 0);
    }
    int n;
    if (ss.ss_family == AF_INET) {
        const struct sockaddr_in* a = (const struct sockaddr_in*)&ss;
        if (inet_ntop(AF_INET, &a->sin_addr, ip, sizeof ip) == NULL) {
            return lyric_string_from_literal((const uint8_t*)"", 0);
        }
        n = snprintf(out, sizeof out, "%s:%u", ip, (unsigned)ntohs(a->sin_port));
    } else if (ss.ss_family == AF_INET6) {
        const struct sockaddr_in6* a = (const struct sockaddr_in6*)&ss;
        if (inet_ntop(AF_INET6, &a->sin6_addr, ip, sizeof ip) == NULL) {
            return lyric_string_from_literal((const uint8_t*)"", 0);
        }
        n = snprintf(out, sizeof out, "[%s]:%u", ip, (unsigned)ntohs(a->sin6_port));
    } else {
        return lyric_string_from_literal((const uint8_t*)"", 0);
    }
    return lyric_string_from_literal((const uint8_t*)out, (int64_t)n);
}

int32_t lyric_sock_connect(const char* host, int32_t port) {
    if (!host || port < 0 || port > 65535) {
        set_err("invalid host/port");
        return -1;
    }
    char portstr[16];
    snprintf(portstr, sizeof(portstr), "%d", (int)port);

    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    struct addrinfo* res = NULL;
    int gai = getaddrinfo(host, portstr, &hints, &res);
    if (gai != 0) {
        set_err("resolve %s: %s", host, gai_strerror(gai));
        return -1;
    }

    int fd = -1;
    int last_errno = 0;
    for (struct addrinfo* ai = res; ai != NULL; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) {
            last_errno = errno;
            continue;
        }
        sock_set_options(fd);
        int rc;
        do {
            rc = connect(fd, ai->ai_addr, ai->ai_addrlen);
        } while (rc < 0 && errno == EINTR);
        if (rc == 0) break; /* connected */
        last_errno = errno;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) {
        set_err("connect %s:%d: %s", host, (int)port,
                last_errno ? strerror(last_errno) : "no usable address");
        return -1;
    }
    return (int32_t)fd;
}

int32_t lyric_sock_listen(const char* ip, int32_t port, int32_t backlog) {
    if (!ip || port < 0 || port > 65535) {
        set_err("invalid bind address/port");
        return -1;
    }
    char portstr[16];
    snprintf(portstr, sizeof(portstr), "%d", (int)port);

    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_PASSIVE | AI_NUMERICHOST; /* ip literal only */

    struct addrinfo* res = NULL;
    int gai = getaddrinfo(ip, portstr, &hints, &res);
    if (gai != 0) {
        set_err("bind address %s: %s", ip, gai_strerror(gai));
        return -1;
    }

    int fd = -1;
    int last_errno = 0;
    for (struct addrinfo* ai = res; ai != NULL; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) {
            last_errno = errno;
            continue;
        }
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
        if (bind(fd, ai->ai_addr, ai->ai_addrlen) == 0 &&
            listen(fd, backlog > 0 ? backlog : 128) == 0) {
            break; /* bound + listening */
        }
        last_errno = errno;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) {
        set_err("listen %s:%d: %s", ip, (int)port,
                last_errno ? strerror(last_errno) : "no usable address");
        return -1;
    }
    /* O_NONBLOCK on the listening fd (issue #6962): lyric_sock_accept_interruptible
     * only polls the fd before calling accept(), so this changes nothing about
     * the fast path -- but it makes the EAGAIN/EWOULDBLOCK "spurious wakeup"
     * branch there actually reachable and correct instead of blocking a losing
     * thread's accept() call (and its wake-pipe poll) when two threads accept
     * concurrently on the same Listener. */
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0) {
        last_errno = errno;
        close(fd);
        set_err("listen %s:%d: fcntl(O_NONBLOCK): %s", ip, (int)port, strerror(last_errno));
        return -1;
    }
    return (int32_t)fd;
}

int32_t lyric_sock_local_port(int32_t fd) {
    struct sockaddr_storage ss;
    socklen_t len = sizeof(ss);
    if (getsockname(fd, (struct sockaddr*)&ss, &len) != 0) {
        set_err("getsockname: %s", strerror(errno));
        return -1;
    }
    if (ss.ss_family == AF_INET) {
        return (int32_t)ntohs(((struct sockaddr_in*)&ss)->sin_port);
    }
    if (ss.ss_family == AF_INET6) {
        return (int32_t)ntohs(((struct sockaddr_in6*)&ss)->sin6_port);
    }
    set_err("getsockname: unknown address family");
    return -1;
}

/* ── SIGPIPE suppression (issue #8460) ────────────────────────────────────
 *
 * A write to a socket whose peer has already closed raises SIGPIPE, which
 * by default kills the whole process (exit 141).  A server must survive a
 * client that disconnects early, so every socket and TLS write path turns
 * the signal into the EPIPE error the callers already report.  The process
 * disposition is left alone (a program writing to a closed stdout pipe
 * should still die): suppression is per fd on macOS (SO_NOSIGPIPE, set
 * wherever this file creates or adopts a socket fd) and per call on Linux
 * (send(MSG_NOSIGNAL) for plain writes; OpenSSL's socket BIO calls
 * write(2) itself, so SSL_* calls run with SIGPIPE blocked on the calling
 * thread and a SIGPIPE they generated is consumed before unblocking,
 * skipped when the caller already had it blocked -- then it stays pending
 * for them, as in lyric_process.c's stdin_write). */
static void sock_set_options(int fd) {
    /* Every socket this file creates or adopts also has Nagle off: a response
     * or an HTTP/2 frame sequence is written in pieces, and the second piece
     * would otherwise wait for the peer's delayed ACK (about 40 ms), which is
     * the cost the dotnet and JVM transports avoid with TCP_NODELAY too. */
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
#if defined(SO_NOSIGPIPE)
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
}

#if defined(SO_NOSIGPIPE)
typedef int sigpipe_guard;
static void sigpipe_block(sigpipe_guard* g) { (void)g; }
static void sigpipe_unblock(sigpipe_guard* g) { (void)g; }
#else
typedef sigset_t sigpipe_guard;
static void sigpipe_block(sigpipe_guard* g) {
    sigset_t set;
    sigemptyset(&set);
    sigaddset(&set, SIGPIPE);
    if (pthread_sigmask(SIG_BLOCK, &set, g) != 0) {
        lyric_panic_msg("cannot block SIGPIPE around a socket write", "lyric_tls.c", __LINE__);
    }
}
static void sigpipe_unblock(sigpipe_guard* g) {
    int saved = errno;
    if (!sigismember(g, SIGPIPE)) {
        sigset_t set;
        sigemptyset(&set);
        sigaddset(&set, SIGPIPE);
        struct timespec zero = {0, 0};
        sigtimedwait(&set, NULL, &zero);
    }
    if (pthread_sigmask(SIG_SETMASK, g, NULL) != 0) {
        lyric_panic_msg("cannot restore the signal mask after a socket write", "lyric_tls.c", __LINE__);
    }
    errno = saved;
}
#endif

/* An accepted socket is blocking whatever the listener is: BSD-derived systems
 * (macOS) hand it the listener's O_NONBLOCK, Linux does not, and every read and
 * write here assumes a blocking descriptor with SO_RCVTIMEO/SO_SNDTIMEO. */
static void accepted_fd_blocking(int fd) {
    sock_set_options(fd);
    int flags = fcntl(fd, F_GETFL);
    if (flags >= 0 && (flags & O_NONBLOCK)) {
        (void)fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
    }
}

int32_t lyric_sock_accept(int32_t listen_fd) {
    /* listen_fd is O_NONBLOCK (lyric_sock_listen, issue #6962), but this
     * function's contract is a blocking accept -- wait via poll(2) whenever
     * accept() would otherwise return EAGAIN/EWOULDBLOCK so callers still
     * see the original blocks-until-a-connection-arrives behavior. */
    int fd;
    for (;;) {
        fd = accept(listen_fd, NULL, NULL);
        if (fd >= 0 || (errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)) {
            break;
        }
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            struct pollfd pfd;
            pfd.fd = listen_fd;
            pfd.events = POLLIN;
            int rc;
            do {
                rc = poll(&pfd, 1, -1);
            } while (rc < 0 && errno == EINTR);
        }
    }
    if (fd < 0) {
        g_sock_accept_errno = errno;
        set_err("accept: %s", strerror(errno));
        return -1;
    }
    accepted_fd_blocking(fd);
    g_sock_accept_errno = 0;
    return (int32_t)fd;
}

int32_t lyric_sock_accept_errno(void) {
    return g_sock_accept_errno;
}

int32_t lyric_sock_accept_error_class(void) {
    switch (g_sock_accept_errno) {
        case ECONNABORTED:
#ifdef EPROTO
        case EPROTO:
#endif
        case ENETDOWN:
        case ENOPROTOOPT:
        case EHOSTDOWN:
#ifdef ENONET
        case ENONET:
#endif
        case EHOSTUNREACH:
        case EOPNOTSUPP:
        case ENETUNREACH:
            return 1;
        case EMFILE:
        case ENFILE:
            return 2;
        default:
            return 0;
    }
}

/* ── Portable accept() interrupt (issue #6806) ────────────────────────── */

int32_t lyric_sock_wake_pipe_new(int32_t* read_fd_out, int32_t* write_fd_out) {
    if (!read_fd_out || !write_fd_out) {
        set_err("lyric_sock_wake_pipe_new: null out-param");
        return -1;
    }
    int fds[2];
#if defined(__linux__)
    if (pipe2(fds, O_CLOEXEC | O_NONBLOCK) != 0) {
        set_err("pipe2: %s", strerror(errno));
        return -1;
    }
#else
    if (pipe(fds) != 0) {
        set_err("pipe: %s", strerror(errno));
        return -1;
    }
    for (int i = 0; i < 2; i++) {
        int flags = fcntl(fds[i], F_GETFD);
        if (flags < 0 || fcntl(fds[i], F_SETFD, flags | FD_CLOEXEC) != 0) {
            set_err("fcntl(FD_CLOEXEC): %s", strerror(errno));
            close(fds[0]);
            close(fds[1]);
            return -1;
        }
        flags = fcntl(fds[i], F_GETFL);
        if (flags < 0 || fcntl(fds[i], F_SETFL, flags | O_NONBLOCK) != 0) {
            set_err("fcntl(O_NONBLOCK): %s", strerror(errno));
            close(fds[0]);
            close(fds[1]);
            return -1;
        }
    }
#endif
    *read_fd_out = fds[0];
    *write_fd_out = fds[1];
    return 0;
}

int32_t lyric_sock_wake_pipe_signal(int32_t write_fd) {
    if (write_fd < 0) return 0;
    uint8_t b = 1;
    ssize_t w;
    do {
        w = write(write_fd, &b, 1);
    } while (w < 0 && errno == EINTR);
    if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
        /* The pipe buffer already holds an unread wake byte -- a previous
         * signal (or this one, racing a concurrent caller) hasn't been
         * drained yet.  Either way, whoever is blocked in
         * lyric_sock_accept_interruptible will observe POLLIN and wake --
         * this is success, not a failure to report. */
        return 0;
    }
    if (w < 0) {
        set_err("write (wake pipe): %s", strerror(errno));
        return -1;
    }
    return 0;
}

int32_t lyric_sock_listener_refuse(int32_t listen_fd) {
    if (listen_fd < 0) return 0;
    /* On Linux shutdown(2) takes a listening socket out of the hash at once, so
     * a connect that arrives while another thread is still inside poll(2) on
     * the old description (which keeps it alive until that call returns) is
     * refused; elsewhere it fails harmlessly. */
    (void)shutdown(listen_fd, SHUT_RDWR);
    int placeholder = socket(AF_INET, SOCK_STREAM, 0);
    if (placeholder < 0) {
        set_err("socket (listener placeholder): %s", strerror(errno));
        return -1;
    }
    /* dup2 swaps the description under the descriptor number, atomically:
     * the number stays allocated (nothing else can be handed it) while the
     * listening socket is released, so a thread that polls or accepts on this
     * number afterwards gets an error, never an unrelated socket (#6883).
     * hostCloseListener releases the number itself. */
    int rc;
    do {
        rc = dup2(placeholder, listen_fd);
    } while (rc < 0 && errno == EINTR);
    int saved = errno;
    close(placeholder);
    if (rc < 0) {
        errno = saved;
        set_err("dup2 (listener placeholder): %s", strerror(errno));
        return -1;
    }
    return 0;
}

int32_t lyric_sock_accept_interruptible(int32_t listen_fd, int32_t wake_read_fd) {
    struct pollfd fds[2];
    fds[0].fd = listen_fd;
    fds[0].events = POLLIN;
    fds[1].fd = wake_read_fd;
    fds[1].events = POLLIN;
    for (;;) {
        fds[0].revents = 0;
        fds[1].revents = 0;
        int rc = poll(fds, 2, -1);
        if (rc < 0) {
            if (errno == EINTR) continue;
            g_sock_accept_errno = errno;
            set_err("poll (accept): %s", strerror(errno));
            return -1;
        }
        if (fds[1].revents & POLLIN) {
            /* Stop requested. Drain whatever is buffered (idempotent-safe
             * against multiple/racing hostStopListener signals) and return
             * the sentinel -- never touch the listening socket here, that
             * stays the caller's job. */
            uint8_t drain[64];
            ssize_t n;
            do {
                n = read(wake_read_fd, drain, sizeof(drain));
            } while (n > 0 || (n < 0 && errno == EINTR));
            g_sock_accept_errno = 0;
            set_err("accept interrupted: listener stopped");
            return -2;
        }
        if (fds[0].revents & POLLIN) {
            int fd;
            do {
                fd = accept(listen_fd, NULL, NULL);
            } while (fd < 0 && errno == EINTR);
            if (fd < 0) {
                if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    /* Spurious wakeup (another thread on this same
                     * listening socket already accepted the pending
                     * connection) -- poll again. listen_fd is O_NONBLOCK
                     * (lyric_sock_listen, issue #6962), so this is the
                     * real EAGAIN/EWOULDBLOCK path rather than a blocking
                     * accept() stalling a losing thread past the wake
                     * pipe. */
                    continue;
                }
                g_sock_accept_errno = errno;
                set_err("accept: %s", strerror(errno));
                return -1;
            }
            accepted_fd_blocking(fd);
            g_sock_accept_errno = 0;
            return (int32_t)fd;
        }
        if (fds[0].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            g_sock_accept_errno = 0;
            set_err("accept: listening socket error");
            return -1;
        }
        if (fds[1].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            /* The wake pipe itself faulted (e.g. its write end was closed
             * without ever being signaled) -- treat this the same as a
             * genuine stop request rather than spin-polling forever on a
             * condition that will never clear. */
            g_sock_accept_errno = 0;
            set_err("accept interrupted: wake pipe closed");
            return -2;
        }
        /* Neither fd signaled anything we recognise -- poll again rather
         * than looping forever on a revents value we don't handle. */
    }
}

int32_t lyric_sock_set_timeouts(int32_t fd, int32_t timeout_ms) {
    if (timeout_ms < 0) {
        set_err("socket timeout must be >= 0, got %d", (int)timeout_ms);
        return -1;
    }
    struct timeval tv;
    tv.tv_sec = timeout_ms / 1000;
    tv.tv_usec = (timeout_ms % 1000) * 1000;
    if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv) != 0 ||
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof tv) != 0) {
        set_err("setsockopt timeout: %s", strerror(errno));
        return -1;
    }
    return 0;
}


static int is_timeout_errno(int e) {
    return e == EAGAIN || e == EWOULDBLOCK;
}

int64_t lyric_sock_read(int32_t fd, uint8_t* buf, int64_t n) {
    if (n <= 0) return 0;
    ssize_t got;
    do {
        got = read(fd, buf, (size_t)n);
    } while (got < 0 && errno == EINTR);
    if (got < 0) {
        if (is_timeout_errno(errno)) {
            set_err("read: timed out");
            return -1;
        }
        set_err("read: %s", strerror(errno));
        return -1;
    }
    return (int64_t)got;
}

int64_t lyric_sock_write(int32_t fd, const uint8_t* buf, int64_t n) {
    int64_t off = 0;
    while (off < n) {
#if defined(MSG_NOSIGNAL)
        ssize_t w = send(fd, buf + off, (size_t)(n - off), MSG_NOSIGNAL);
#else
        ssize_t w = write(fd, buf + off, (size_t)(n - off));
#endif
        if (w < 0) {
            if (errno == EINTR) continue;
            if (is_timeout_errno(errno)) {
                set_err("write: timed out");
                return -1;
            }
            set_err("write: %s", strerror(errno));
            return -1;
        }
        if (w == 0) {
            set_err("write: no progress");
            return -1;
        }
        off += w;
    }
    return n;
}

/* ── LyricList[Byte] <-> raw-buffer bridging (issue #6103 item C) ──────
 *
 * `Std.TcpHost`'s `hostRead`/`hostWrite` are Result[slice[Byte], TcpError]
 * seams, but lyric_sock_read/write (like lyric_tls_read/write below) take
 * a raw uint8_t* -- and the `_kernel_native/` twin cannot marshal a raw
 * scratch buffer into a `slice[Byte]` itself (no NativePtr-arithmetic
 * byte-at-offset primitive is exposed to Lyric outside this kind of C
 * helper). These four mirror lyric_file_read_bytes's own
 * LyricList-buffer bridging (lyric_fs.c): one 64-bit slot per byte
 * (D-N-015 -- slice[Byte] and List[Byte] share this representation on
 * native), scalar elements (elems_are_refs = 0). The *_bytes read helpers
 * follow the file kernel's return-plus-ok-flag protocol (a NULL return
 * would leak the caller's `newList()`-equivalent the moment the extern
 * call overwrote the slot); the write helpers take the already-built
 * LyricList* directly -- the Lyric-side `extern func` declares this
 * parameter as `slice[Byte]` (not `NativePtr[Byte]`), the same direct
 * `List[Byte]`-typed-parameter shape `_kernel_native/file_host.l`'s
 * `rtWriteBytes` already uses, so the real LyricList* pointer arrives
 * with no Lyric-side marshaling at all -- slice[Byte] and List[Byte]
 * share one representation on native (D-N-015). */
LyricList* lyric_sock_read_bytes(int32_t fd, int64_t max_bytes, int32_t* ok) {
    LyricList* list = lyric_list_new(0);
    if (max_bytes <= 0) {
        *ok = 1;
        return list;
    }
    uint8_t* buf = (uint8_t*)malloc((size_t)max_bytes);
    if (!buf) {
        set_err("out of memory");
        *ok = 0;
        return list;
    }
    int64_t n = lyric_sock_read(fd, buf, max_bytes);
    if (n < 0) {
        free(buf);
        *ok = 0;
        return list;
    }
    for (int64_t i = 0; i < n; i++) {
        lyric_list_push(list, (int64_t)buf[i]);
    }
    free(buf);
    *ok = 1;
    return list;
}

int64_t lyric_sock_write_bytes(int32_t fd, void* bytes_list) {
    LyricList* list = (LyricList*)bytes_list;
    int64_t n = list ? list->len : 0;
    if (n <= 0) return 0;
    uint8_t* buf = (uint8_t*)malloc((size_t)n);
    if (!buf) {
        set_err("out of memory");
        return -1;
    }
    for (int64_t i = 0; i < n; i++) {
        buf[i] = (uint8_t)(list->data[i] & 0xff);
    }
    int64_t rc = lyric_sock_write(fd, buf, n);
    free(buf);
    return rc;
}

/* ── Non-blocking forms for the async I/O reactor (#8494) ─────────────── */

/* One accept attempt that never blocks (the listener is O_NONBLOCK): the new
 * descriptor (made blocking, as lyric_sock_accept does), -2 when no
 * connection is pending, or -1 with the accept error recorded. */
int32_t lyric_sock_try_accept(int32_t listen_fd) {
    for (;;) {
        int fd = accept(listen_fd, NULL, NULL);
        if (fd >= 0) {
            accepted_fd_blocking(fd);
            g_sock_accept_errno = 0;
            return (int32_t)fd;
        }
        if (errno == EINTR) {
            continue;
        }
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            return -2;
        }
        g_sock_accept_errno = errno;
        set_err("accept: %s", strerror(errno));
        return -1;
    }
}

/* One read attempt that never blocks: *status is 1 with the bytes read (an
 * empty list at end of stream), 2 when nothing is available yet, 0 on error. */
LyricList* lyric_sock_try_read_bytes(int32_t fd, int64_t max_bytes, int32_t* status) {
    LyricList* list = lyric_list_new(0);
    if (max_bytes <= 0) {
        *status = 1;
        return list;
    }
    uint8_t* buf = (uint8_t*)malloc((size_t)max_bytes);
    if (!buf) {
        set_err("out of memory");
        *status = 0;
        return list;
    }
    ssize_t got;
    do {
        got = recv(fd, buf, (size_t)max_bytes, MSG_DONTWAIT);
    } while (got < 0 && errno == EINTR);
    if (got < 0) {
        free(buf);
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            *status = 2;
        } else {
            set_err("read: %s", strerror(errno));
            *status = 0;
        }
        return list;
    }
    for (ssize_t i = 0; i < got; i++) {
        lyric_list_push(list, (int64_t)buf[i]);
    }
    free(buf);
    *status = 1;
    return list;
}

/* ── Sends that never wait for room ───────────────────────────────────────
 *
 * Linux honours send(MSG_DONTWAIT).  XNU does not: there the flag only keeps
 * send from waiting for the send buffer's lock, and a send to a full buffer
 * still sleeps until the peer reads (or SO_SNDTIMEO passes), however small
 * the write.  O_NONBLOCK would do it, but it belongs to the socket, so
 * switching it for one call and back would fail a blocking read another
 * thread starts on the same connection meanwhile (D405 item 5 turns the same
 * switch down on Winsock).  macOS instead relies on what poll promises: a
 * socket it reports writable has at least SO_SNDLOWAT bytes of room, and a
 * send of no more than the room never waits.  So there one send carries at
 * most SO_SNDLOWAT bytes (2 KiB by default) and callers loop; only this
 * connection's writer takes room away, and a connection has one writer.
 * recv(MSG_DONTWAIT) is honoured on both systems. */

/* The most bytes send_now may carry on `fd` at this moment: 0 when the send
 * buffer is full, -1 with errno on error. */
static int64_t send_room(int fd) {
#if defined(__APPLE__)
    struct pollfd p;
    p.fd = fd;
    p.events = POLLOUT;
    p.revents = 0;
    int rc;
    do {
        rc = poll(&p, 1, 0);
    } while (rc < 0 && errno == EINTR);
    if (rc < 0) return -1;
    if (rc == 0) return 0;
    /* An error or hang-up reports as ready too: the send returns it at once. */
    int lowat = 0;
    socklen_t len = sizeof lowat;
    if (getsockopt(fd, SOL_SOCKET, SO_SNDLOWAT, &lowat, &len) != 0 || lowat < 1) {
        lowat = 1;
    }
    return (int64_t)lowat;
#else
    (void)fd;
    return INT64_MAX;
#endif
}

/* One send of `n` bytes, `n` no more than send_room just returned: the count
 * sent, or -1 with errno (EAGAIN or EWOULDBLOCK when the buffer is full).
 * Never raises SIGPIPE. */
static ssize_t send_now(int fd, const uint8_t* buf, size_t n) {
    int flags = 0;
#if !defined(__APPLE__)
    flags |= MSG_DONTWAIT;
#endif
#if defined(MSG_NOSIGNAL)
    flags |= MSG_NOSIGNAL; /* macOS: SO_NOSIGPIPE, see sock_set_options */
#endif
    ssize_t w;
    do {
        w = send(fd, buf, n, flags);
    } while (w < 0 && errno == EINTR);
    return w;
}

/* One write attempt that never blocks, of the bytes from `offset` on: the
 * number written (0 when there is nothing left), -2 when the send buffer is
 * full, -1 on error. */
int64_t lyric_sock_try_write_bytes(int32_t fd, void* bytes_list, int64_t offset) {
    LyricList* list = (LyricList*)bytes_list;
    int64_t n = (list ? list->len : 0) - offset;
    if (n <= 0) {
        return 0;
    }
    if (n > LYRIC_SOCK_TRY_WRITE_CHUNK) {
        n = LYRIC_SOCK_TRY_WRITE_CHUNK;
    }
    int64_t room = send_room(fd);
    if (room < 0) {
        set_err("write: %s", strerror(errno));
        return -1;
    }
    if (room == 0) {
        return -2;
    }
    if (n > room) {
        n = room;
    }
    uint8_t* buf = (uint8_t*)malloc((size_t)n);
    if (!buf) {
        set_err("out of memory");
        return -1;
    }
    for (int64_t i = 0; i < n; i++) {
        buf[i] = (uint8_t)(list->data[offset + i] & 0xff);
    }
    ssize_t w = send_now(fd, buf, (size_t)n);
    int send_errno = errno;
    free(buf);
    errno = send_errno;
    if (w < 0) {
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            return -2;
        }
        set_err("write: %s", strerror(errno));
        return -1;
    }
    return (int64_t)w;
}

/* The receive timeout lyric_sock_set_timeouts gave `fd`, in milliseconds,
 * or -1 for none. */
int32_t lyric_sock_io_timeout_ms(int32_t fd) {
    struct timeval tv;
    socklen_t len = sizeof tv;
    if (getsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, &len) != 0) {
        return -1;
    }
    int64_t ms = (int64_t)tv.tv_sec * 1000 + tv.tv_usec / 1000;
    if (ms <= 0) {
        return -1;
    }
    return ms > 2147483647 ? 2147483647 : (int32_t)ms;
}

/* ── Bounded operations (#9090) ───────────────────────────────────────── */

/* Waits until `fd` is ready for `events`, `deadline_ns` (0: none) passes or
 * `wake_fd` (-1: none) becomes readable.  An error or hang-up on `fd` counts
 * as ready: the read or write that follows reports it.  `what` names the
 * operation in last_error. */
static int bounded_wait(int fd, short events, int64_t deadline_ns, int32_t wake_fd, const char* what) {
    for (;;) {
        int timeout = -1;
        if (deadline_ns != 0) {
            int64_t left = deadline_ns - lyric_monotonic_nanos();
            if (left <= 0) {
                set_err("%s: timed out", what);
                return LYRIC_BOUNDED_DEADLINE;
            }
            /* Rounded up, so the poll never returns just before the deadline. */
            int64_t ms = (left + 999999) / 1000000;
            timeout = ms > 2147483647 ? 2147483647 : (int)ms;
        }
        struct pollfd p[2];
        p[0].fd = fd;
        p[0].events = events;
        p[0].revents = 0;
        nfds_t n = 1;
        if (wake_fd >= 0) {
            p[1].fd = wake_fd;
            p[1].events = POLLIN;
            p[1].revents = 0;
            n = 2;
        }
        int rc = poll(p, n, timeout);
        if (rc < 0) {
            if (errno == EINTR) continue;
            set_err("%s: poll: %s", what, strerror(errno));
            return LYRIC_BOUNDED_ERROR;
        }
        if (rc == 0) continue; /* the deadline test above decides */
        if (n == 2 && p[1].revents != 0) {
            set_err("%s: interrupted", what);
            return LYRIC_BOUNDED_INTERRUPTED;
        }
        if (p[0].revents != 0) return LYRIC_BOUNDED_OK;
    }
}

/* Switches O_NONBLOCK on or off; 0, or -1 with last_error set. */
static int set_nonblocking(int fd, int on) {
    int flags = fcntl(fd, F_GETFL);
    if (flags < 0) {
        set_err("fcntl(F_GETFL): %s", strerror(errno));
        return -1;
    }
    int want = on ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK);
    if (want != flags && fcntl(fd, F_SETFL, want) != 0) {
        set_err("fcntl(F_SETFL): %s", strerror(errno));
        return -1;
    }
    return 0;
}

/* Back to blocking mode on a path that already has an error to report:
 * last_error keeps that error. */
static void set_nonblocking_quiet(int fd, int on) {
    int flags = fcntl(fd, F_GETFL);
    if (flags >= 0) {
        (void)fcntl(fd, F_SETFL, on ? (flags | O_NONBLOCK) : (flags & ~O_NONBLOCK));
    }
}

/* One name lookup on a helper thread.  The waiter and the helper share the
 * job under g_resolve_mutex; whichever of them finishes last frees it. */
typedef struct {
    char* host;
    char port[16];
    struct addrinfo* res;
    int gai;
    int done;      /* the helper has stored res/gai */
    int abandoned; /* the waiter gave up: the helper frees the job */
    int done_fd;   /* written by the helper when done */
} resolve_job;

static pthread_mutex_t g_resolve_mutex = PTHREAD_MUTEX_INITIALIZER;

/* The most name lookups that may be in flight at once, abandoned ones
 * included: a helper counts from the moment its thread starts until its
 * getaddrinfo returns, not until the waiter stops waiting.  A further bounded
 * connect to a name fails with LYRIC_BOUNDED_ERROR ("too many name lookups in
 * flight") until one returns, so a resolver that never answers costs at most
 * this many threads however many short-deadline requests arrive (#9137, D608).
 * Guarded by g_resolve_mutex. */
#define LYRIC_RESOLVE_MAX_INFLIGHT 32
static int g_resolve_inflight = 0;

/* The lookup the helper thread runs.  Internal test seam: lyric_tls_test.c
 * swaps it to hold lookups open; nothing else assigns it. */
int (*lyric_resolve_lookup_hook)(const char*, const char*, const struct addrinfo*, struct addrinfo**) = getaddrinfo;

static void resolve_job_free(resolve_job* j) {
    if (j->res) freeaddrinfo(j->res);
    if (j->done_fd >= 0) close(j->done_fd);
    free(j->host);
    free(j);
}

static void* resolve_main(void* arg) {
    resolve_job* j = (resolve_job*)arg;
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo* res = NULL;
    int gai = lyric_resolve_lookup_hook(j->host, j->port, &hints, &res);
    pthread_mutex_lock(&g_resolve_mutex);
    g_resolve_inflight--;
    j->res = res;
    j->gai = gai;
    j->done = 1;
    int abandoned = j->abandoned;
    if (!abandoned) {
        uint8_t b = 1;
        ssize_t w;
        do {
            w = write(j->done_fd, &b, 1);
        } while (w < 0 && errno == EINTR);
    }
    pthread_mutex_unlock(&g_resolve_mutex);
    if (abandoned) resolve_job_free(j);
    return NULL;
}

/* getaddrinfo within the limits.  An address literal never leaves the
 * calling thread; a name is looked up on a detached helper thread, since
 * getaddrinfo itself cannot be given a deadline or interrupted.  A helper
 * whose waiter gave up lives until its getaddrinfo returns, so lookups that
 * keep timing out against a resolver that never answers hold one thread each
 * for the resolver's own timeout, up to LYRIC_RESOLVE_MAX_INFLIGHT. */
static int resolve_bounded(const char* host, const char* portstr, int64_t deadline_ns, int32_t wake_fd,
                           struct addrinfo** out) {
    struct addrinfo hints;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV;
    if (getaddrinfo(host, portstr, &hints, out) == 0) return LYRIC_BOUNDED_OK;
    *out = NULL;

    resolve_job* j = (resolve_job*)calloc(1, sizeof(resolve_job));
    if (j) {
        j->done_fd = -1;
        j->host = strdup(host);
    }
    if (!j || !j->host) {
        set_err("out of memory");
        if (j) resolve_job_free(j);
        return LYRIC_BOUNDED_ERROR;
    }
    int fds[2] = {-1, -1};
    if (lyric_sock_wake_pipe_new(&fds[0], &fds[1]) != 0) {
        resolve_job_free(j);
        return LYRIC_BOUNDED_ERROR;
    }
    snprintf(j->port, sizeof(j->port), "%s", portstr);
    j->done_fd = fds[1];
    pthread_mutex_lock(&g_resolve_mutex);
    int at_cap = g_resolve_inflight >= LYRIC_RESOLVE_MAX_INFLIGHT;
    if (!at_cap) g_resolve_inflight++;
    pthread_mutex_unlock(&g_resolve_mutex);
    if (at_cap) {
        set_err("resolve %s: too many name lookups in flight", host);
        close(fds[0]);
        resolve_job_free(j);
        return LYRIC_BOUNDED_ERROR;
    }
    pthread_attr_t attr;
    pthread_t tid;
    pthread_attr_init(&attr);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
    int rc = pthread_create(&tid, &attr, resolve_main, j);
    pthread_attr_destroy(&attr);
    if (rc != 0) {
        pthread_mutex_lock(&g_resolve_mutex);
        g_resolve_inflight--;
        pthread_mutex_unlock(&g_resolve_mutex);
        set_err("resolve %s: cannot start the lookup thread: %s", host, strerror(rc));
        close(fds[0]);
        resolve_job_free(j);
        return LYRIC_BOUNDED_ERROR;
    }
    char what[160];
    snprintf(what, sizeof(what), "resolve %s", host);
    int st = bounded_wait(fds[0], POLLIN, deadline_ns, wake_fd, what);
    pthread_mutex_lock(&g_resolve_mutex);
    if (!j->done) {
        /* Still looking: the helper frees the job when getaddrinfo returns,
         * and no longer writes to the pipe, whose read end closes here. */
        j->abandoned = 1;
        pthread_mutex_unlock(&g_resolve_mutex);
        close(fds[0]);
        if (st == LYRIC_BOUNDED_OK) {
            set_err("%s: the lookup ended without an answer", what);
            st = LYRIC_BOUNDED_ERROR;
        }
        return st;
    }
    pthread_mutex_unlock(&g_resolve_mutex);
    close(fds[0]);
    /* The lookup finished, so its answer stands even if a limit passed in
     * the same instant: the connect that follows tests the limits again. */
    if (j->gai != 0) {
        set_err("resolve %s: %s", host, gai_strerror(j->gai));
        resolve_job_free(j);
        return LYRIC_BOUNDED_ERROR;
    }
    *out = j->res;
    j->res = NULL;
    resolve_job_free(j);
    return LYRIC_BOUNDED_OK;
}

static int32_t bounded_fd_result(int st) {
    return st == LYRIC_BOUNDED_DEADLINE ? -2 : st == LYRIC_BOUNDED_INTERRUPTED ? -3 : -1;
}

int32_t lyric_sock_connect_bounded(const char* host, int32_t port, int64_t deadline_ns, int32_t wake_fd) {
    if (deadline_ns == 0 && wake_fd < 0) return lyric_sock_connect(host, port);
    if (!host || port < 0 || port > 65535) {
        set_err("invalid host/port");
        return -1;
    }
    char portstr[16];
    snprintf(portstr, sizeof(portstr), "%d", (int)port);
    char what[200];
    snprintf(what, sizeof(what), "connect %s:%d", host, (int)port);

    struct addrinfo* res = NULL;
    int st = resolve_bounded(host, portstr, deadline_ns, wake_fd, &res);
    if (st != LYRIC_BOUNDED_OK) return bounded_fd_result(st);

    int fd = -1;
    int last_errno = 0;
    for (struct addrinfo* ai = res; ai != NULL; ai = ai->ai_next) {
        fd = socket(ai->ai_family, ai->ai_socktype, ai->ai_protocol);
        if (fd < 0) {
            last_errno = errno;
            continue;
        }
        sock_set_options(fd);
        if (set_nonblocking(fd, 1) != 0) {
            last_errno = errno;
            close(fd);
            fd = -1;
            continue;
        }
        int rc = connect(fd, ai->ai_addr, ai->ai_addrlen);
        /* An interrupted connect carries on in the background, like one
         * that reports EINPROGRESS: wait for the socket to become writable
         * and read the outcome from SO_ERROR. */
        if (rc != 0 && (errno == EINPROGRESS || errno == EINTR)) {
            st = bounded_wait(fd, POLLOUT, deadline_ns, wake_fd, what);
            if (st == LYRIC_BOUNDED_DEADLINE || st == LYRIC_BOUNDED_INTERRUPTED) {
                close(fd);
                freeaddrinfo(res);
                return bounded_fd_result(st);
            }
            int soerr = 0;
            socklen_t len = sizeof soerr;
            if (st != LYRIC_BOUNDED_OK) {
                soerr = EIO;
            } else if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &len) != 0) {
                soerr = errno;
            }
            rc = soerr == 0 ? 0 : -1;
            errno = soerr;
        }
        if (rc == 0 && set_nonblocking(fd, 0) == 0) break; /* connected */
        last_errno = errno;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);
    if (fd < 0) {
        set_err("%s: %s", what, last_errno ? strerror(last_errno) : "no usable address");
        return -1;
    }
    return (int32_t)fd;
}

LyricList* lyric_sock_read_bytes_bounded(int32_t fd, int64_t max_bytes, int64_t deadline_ns, int32_t wake_fd,
                                         int32_t* status) {
    LyricList* list = lyric_list_new(0);
    if (max_bytes <= 0) {
        *status = LYRIC_BOUNDED_OK;
        return list;
    }
    uint8_t* buf = (uint8_t*)malloc((size_t)max_bytes);
    if (!buf) {
        set_err("out of memory");
        *status = LYRIC_BOUNDED_ERROR;
        return list;
    }
    for (;;) {
        ssize_t got = recv(fd, buf, (size_t)max_bytes, MSG_DONTWAIT);
        if (got >= 0) {
            for (ssize_t i = 0; i < got; i++) {
                lyric_list_push(list, (int64_t)buf[i]);
            }
            *status = LYRIC_BOUNDED_OK;
            break;
        }
        if (errno == EINTR) continue;
        if (errno != EAGAIN && errno != EWOULDBLOCK) {
            set_err("read: %s", strerror(errno));
            *status = LYRIC_BOUNDED_ERROR;
            break;
        }
        int st = bounded_wait(fd, POLLIN, deadline_ns, wake_fd, "read");
        if (st != LYRIC_BOUNDED_OK) {
            *status = st;
            break;
        }
    }
    free(buf);
    return list;
}

int32_t lyric_sock_write_bytes_bounded(int32_t fd, void* bytes_list, int64_t deadline_ns, int32_t wake_fd) {
    LyricList* list = (LyricList*)bytes_list;
    int64_t n = list ? list->len : 0;
    if (n <= 0) return LYRIC_BOUNDED_OK;
    uint8_t* buf = (uint8_t*)malloc((size_t)n);
    if (!buf) {
        set_err("out of memory");
        return LYRIC_BOUNDED_ERROR;
    }
    for (int64_t i = 0; i < n; i++) {
        buf[i] = (uint8_t)(list->data[i] & 0xff);
    }
    int st = LYRIC_BOUNDED_OK;
    int64_t off = 0;
    while (off < n) {
        int64_t room = send_room(fd);
        ssize_t w = -1;
        if (room == 0) {
            errno = EAGAIN;
        } else if (room > 0) {
            w = send_now(fd, buf + off, (size_t)(n - off < room ? n - off : room));
        }
        if (w > 0) {
            off += w;
            continue;
        }
        if (w == 0 || (errno != EAGAIN && errno != EWOULDBLOCK)) {
            set_err("write: %s", w == 0 ? "no progress" : strerror(errno));
            st = LYRIC_BOUNDED_ERROR;
            break;
        }
        st = bounded_wait(fd, POLLOUT, deadline_ns, wake_fd, "write");
        if (st != LYRIC_BOUNDED_OK) break;
    }
    free(buf);
    return st;
}

/* The registered wake pipes, under lyric_global_lock. */
typedef struct {
    void* key;
    int32_t write_fd;
} cancel_wake_entry;

static cancel_wake_entry* g_cancel_wakes = NULL;
static size_t g_cancel_wake_count = 0;
static size_t g_cancel_wake_cap = 0;

void lyric_cancel_wake_register(void* key, int32_t write_fd) {
    lyric_global_lock();
    if (g_cancel_wake_count == g_cancel_wake_cap) {
        size_t cap = g_cancel_wake_cap ? g_cancel_wake_cap * 2 : 8;
        cancel_wake_entry* grown = (cancel_wake_entry*)realloc(g_cancel_wakes, cap * sizeof(cancel_wake_entry));
        if (!grown) {
            lyric_global_unlock();
            lyric_panic_msg("out of memory registering a cancellation wake-up", "lyric_tls.c", __LINE__);
        }
        g_cancel_wakes = grown;
        g_cancel_wake_cap = cap;
    }
    g_cancel_wakes[g_cancel_wake_count].key = key;
    g_cancel_wakes[g_cancel_wake_count].write_fd = write_fd;
    g_cancel_wake_count++;
    lyric_global_unlock();
}

void lyric_cancel_wake_unregister(void* key, int32_t write_fd) {
    lyric_global_lock();
    for (size_t i = 0; i < g_cancel_wake_count; i++) {
        if (g_cancel_wakes[i].key == key && g_cancel_wakes[i].write_fd == write_fd) {
            g_cancel_wakes[i] = g_cancel_wakes[g_cancel_wake_count - 1];
            g_cancel_wake_count--;
            break;
        }
    }
    lyric_global_unlock();
}

void lyric_cancel_wake_signal(void* key) {
    lyric_global_lock();
    for (size_t i = 0; i < g_cancel_wake_count; i++) {
        if (g_cancel_wakes[i].key == key) {
            (void)lyric_sock_wake_pipe_signal(g_cancel_wakes[i].write_fd);
        }
    }
    lyric_global_unlock();
}

/* ── OpenSSL 3.x dynamic binding ──────────────────────────────────────── */

/* Opaque OpenSSL types (we only ever hold pointers). */
typedef struct ossl_method ossl_method;
typedef struct ossl_ssl_ctx ossl_ssl_ctx;
typedef struct ossl_ssl ossl_ssl;
typedef struct ossl_x509 ossl_x509;
typedef struct ossl_evp_pkey ossl_evp_pkey;
typedef struct ossl_bio ossl_bio;
typedef struct ossl_x509_store ossl_x509_store;
typedef int (*ossl_pw_cb)(char*, int, int, void*);
typedef int (*ossl_alpn_cb)(ossl_ssl*, const unsigned char**, unsigned char*,
                            const unsigned char*, unsigned int, void*);

/* ABI constants (OpenSSL 3.x, stable). */
#define OSSL_TLS1_2_VERSION 0x0303
#define OSSL_TLS1_3_VERSION 0x0304
#define OSSL_SSL_CTRL_SET_TLSEXT_HOSTNAME 55
#define OSSL_TLSEXT_NAMETYPE_host_name 0
#define OSSL_SSL_CTRL_SET_MIN_PROTO_VERSION 123
/* SSL_CTX_add1_chain_cert(ctx,x509) is a macro (SSL_CTX_ctrl(ctx,
 * SSL_CTRL_CHAIN_CERT,1,x509)) in OpenSSL's ssl.h, not a real exported
 * dynamic symbol — dlsym("SSL_CTX_add1_chain_cert") always fails.  Call
 * through SSL_CTX_ctrl directly, matching OSSL_SSL_CTRL_SET_MIN_PROTO_VERSION
 * above (#6125). */
#define OSSL_SSL_CTRL_CHAIN_CERT 89
#define OSSL_SSL_VERIFY_NONE 0x00
#define OSSL_SSL_VERIFY_PEER 0x01
#define OSSL_SSL_VERIFY_FAIL_IF_NO_PEER_CERT 0x02
#define OSSL_SSL_ERROR_WANT_READ 2
#define OSSL_SSL_ERROR_WANT_WRITE 3
#define OSSL_SSL_ERROR_ZERO_RETURN 6
#define OSSL_X509_V_OK 0
#define OSSL_SSL_TLSEXT_ERR_OK 0
#define OSSL_SSL_TLSEXT_ERR_NOACK 3

struct ossl_fns {
    const ossl_method* (*TLS_client_method)(void);
    const ossl_method* (*TLS_server_method)(void);
    ossl_ssl_ctx* (*SSL_CTX_new)(const ossl_method*);
    void (*SSL_CTX_free)(ossl_ssl_ctx*);
    long (*SSL_CTX_ctrl)(ossl_ssl_ctx*, int, long, void*);
    int (*SSL_CTX_set_default_verify_paths)(ossl_ssl_ctx*);
    ossl_x509_store* (*SSL_CTX_get_cert_store)(const ossl_ssl_ctx*);
    void (*SSL_CTX_set_verify)(ossl_ssl_ctx*, int, void*);
    int (*SSL_CTX_use_certificate)(ossl_ssl_ctx*, ossl_x509*);
    int (*SSL_CTX_use_PrivateKey)(ossl_ssl_ctx*, ossl_evp_pkey*);
    int (*SSL_CTX_check_private_key)(const ossl_ssl_ctx*);
    int (*SSL_CTX_set_alpn_protos)(ossl_ssl_ctx*, const unsigned char*, unsigned int);
    void (*SSL_CTX_set_alpn_select_cb)(ossl_ssl_ctx*, ossl_alpn_cb, void*);
    ossl_ssl* (*SSL_new)(ossl_ssl_ctx*);
    void (*SSL_free)(ossl_ssl*);
    int (*SSL_set_fd)(ossl_ssl*, int);
    long (*SSL_ctrl)(ossl_ssl*, int, long, void*);
    int (*SSL_set1_host)(ossl_ssl*, const char*);
    int (*SSL_set_alpn_protos)(ossl_ssl*, const unsigned char*, unsigned int);
    int (*SSL_connect)(ossl_ssl*);
    int (*SSL_accept)(ossl_ssl*);
    int (*SSL_read)(ossl_ssl*, void*, int);
    int (*SSL_write)(ossl_ssl*, const void*, int);
    int (*SSL_shutdown)(ossl_ssl*);
    uint64_t (*SSL_set_options)(ossl_ssl*, uint64_t);
    int (*SSL_has_pending)(const ossl_ssl*);
    int (*SSL_get_fd)(const ossl_ssl*);
    int (*SSL_get_error)(const ossl_ssl*, int);
    long (*SSL_get_verify_result)(const ossl_ssl*);
    void (*SSL_get0_alpn_selected)(const ossl_ssl*, const unsigned char**, unsigned int*);
    int (*SSL_select_next_proto)(unsigned char**, unsigned char*, const unsigned char*,
                                 unsigned int, const unsigned char*, unsigned int);
    /* libcrypto */
    ossl_bio* (*BIO_new_mem_buf)(const void*, int);
    int (*BIO_free)(ossl_bio*);
    ossl_x509* (*PEM_read_bio_X509)(ossl_bio*, ossl_x509**, ossl_pw_cb, void*);
    void (*X509_free)(ossl_x509*);
    int (*X509_STORE_add_cert)(ossl_x509_store*, ossl_x509*);
    ossl_evp_pkey* (*PEM_read_bio_PrivateKey)(ossl_bio*, ossl_evp_pkey**, ossl_pw_cb, void*);
    void (*EVP_PKEY_free)(ossl_evp_pkey*);
    unsigned long (*ERR_get_error)(void);
    void (*ERR_error_string_n)(unsigned long, char*, size_t);
    unsigned long (*OpenSSL_version_num)(void);
    int (*OPENSSL_init_crypto)(uint64_t, const void*);
};

/* OPENSSL_INIT_NO_ATEXIT (openssl/crypto.h; stable ABI since 1.1.1b). */
#define LYRIC_OPENSSL_INIT_NO_ATEXIT 0x00080000ULL

static struct ossl_fns O;
static int g_tls_loaded = 0;   /* 1 = symbols resolved, -1 = load failed */
static pthread_once_t g_tls_once = PTHREAD_ONCE_INIT;

static void* dlopen_any(const char* const* names) {
    for (int i = 0; names[i]; i++) {
        /* RTLD_LOCAL: every symbol is resolved explicitly via dlsym below, so
         * there is no need to widen the process's global symbol namespace with
         * libssl/libcrypto exports. */
        void* h = dlopen(names[i], RTLD_NOW | RTLD_LOCAL);
        if (h) return h;
#if defined(__APPLE__)
        /* macOS ships no OpenSSL 3 and dyld's fallback path covers neither
         * Homebrew's Apple-silicon prefix nor MacPorts, so look in the places
         * a package manager puts the versioned library. */
        static const char* const prefixes[] = {
            "/opt/homebrew/opt/openssl@3/lib", "/opt/homebrew/lib",
            "/usr/local/opt/openssl@3/lib", "/usr/local/lib", "/opt/local/lib", NULL};
        for (int p = 0; prefixes[p]; p++) {
            char path[512];
            snprintf(path, sizeof path, "%s/%s", prefixes[p], names[i]);
            h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
            if (h) return h;
        }
#endif
    }
    return NULL;
}

/* Resolve one symbol; on failure record it and flip *ok to 0. */
static void* resolve(void* h, const char* name, int* ok) {
    void* p = dlsym(h, name);
    if (!p) {
        if (*ok) set_load_err("OpenSSL symbol not found: %s", name);
        *ok = 0;
    }
    return p;
}

static void load_openssl(void) {
    /* Only the VERSIONED 3.x sonames are loaded — never the unversioned
     * `libssl.so`/`libssl.dylib` dev symlinks, which could silently bind a
     * pre-3.x OpenSSL whose ABI this file's hand-rolled view does not match
     * (D128 "OpenSSL 3.x ABI only"; #6116). */
#if defined(__APPLE__)
    static const char* const crypto_names[] = {"libcrypto.3.dylib", NULL};
    static const char* const ssl_names[] = {"libssl.3.dylib", NULL};
#else
    static const char* const crypto_names[] = {"libcrypto.so.3", NULL};
    static const char* const ssl_names[] = {"libssl.so.3", NULL};
#endif
    void* hc = dlopen_any(crypto_names);
    void* hs = dlopen_any(ssl_names);
    if (!hc || !hs) {
        set_load_err("cannot load OpenSSL 3.x (libssl.so.3 / libcrypto.so.3 not found)");
        g_tls_loaded = -1;
        return;
    }
    int ok = 1;
    O.TLS_client_method = (const ossl_method* (*)(void))resolve(hs, "TLS_client_method", &ok);
    O.TLS_server_method = (const ossl_method* (*)(void))resolve(hs, "TLS_server_method", &ok);
    O.SSL_CTX_new = (ossl_ssl_ctx* (*)(const ossl_method*))resolve(hs, "SSL_CTX_new", &ok);
    O.SSL_CTX_free = (void (*)(ossl_ssl_ctx*))resolve(hs, "SSL_CTX_free", &ok);
    O.SSL_CTX_ctrl = (long (*)(ossl_ssl_ctx*, int, long, void*))resolve(hs, "SSL_CTX_ctrl", &ok);
    O.SSL_CTX_set_default_verify_paths =
        (int (*)(ossl_ssl_ctx*))resolve(hs, "SSL_CTX_set_default_verify_paths", &ok);
    O.SSL_CTX_get_cert_store =
        (ossl_x509_store* (*)(const ossl_ssl_ctx*))resolve(hs, "SSL_CTX_get_cert_store", &ok);
    O.SSL_CTX_set_verify = (void (*)(ossl_ssl_ctx*, int, void*))resolve(hs, "SSL_CTX_set_verify", &ok);
    O.SSL_CTX_use_certificate =
        (int (*)(ossl_ssl_ctx*, ossl_x509*))resolve(hs, "SSL_CTX_use_certificate", &ok);
    O.SSL_CTX_use_PrivateKey =
        (int (*)(ossl_ssl_ctx*, ossl_evp_pkey*))resolve(hs, "SSL_CTX_use_PrivateKey", &ok);
    O.SSL_CTX_check_private_key =
        (int (*)(const ossl_ssl_ctx*))resolve(hs, "SSL_CTX_check_private_key", &ok);
    O.SSL_CTX_set_alpn_protos =
        (int (*)(ossl_ssl_ctx*, const unsigned char*, unsigned int))resolve(hs, "SSL_CTX_set_alpn_protos", &ok);
    O.SSL_CTX_set_alpn_select_cb =
        (void (*)(ossl_ssl_ctx*, ossl_alpn_cb, void*))resolve(hs, "SSL_CTX_set_alpn_select_cb", &ok);
    O.SSL_new = (ossl_ssl* (*)(ossl_ssl_ctx*))resolve(hs, "SSL_new", &ok);
    O.SSL_free = (void (*)(ossl_ssl*))resolve(hs, "SSL_free", &ok);
    O.SSL_set_fd = (int (*)(ossl_ssl*, int))resolve(hs, "SSL_set_fd", &ok);
    O.SSL_ctrl = (long (*)(ossl_ssl*, int, long, void*))resolve(hs, "SSL_ctrl", &ok);
    O.SSL_set1_host = (int (*)(ossl_ssl*, const char*))resolve(hs, "SSL_set1_host", &ok);
    O.SSL_set_alpn_protos =
        (int (*)(ossl_ssl*, const unsigned char*, unsigned int))resolve(hs, "SSL_set_alpn_protos", &ok);
    O.SSL_connect = (int (*)(ossl_ssl*))resolve(hs, "SSL_connect", &ok);
    O.SSL_accept = (int (*)(ossl_ssl*))resolve(hs, "SSL_accept", &ok);
    O.SSL_read = (int (*)(ossl_ssl*, void*, int))resolve(hs, "SSL_read", &ok);
    O.SSL_write = (int (*)(ossl_ssl*, const void*, int))resolve(hs, "SSL_write", &ok);
    O.SSL_shutdown = (int (*)(ossl_ssl*))resolve(hs, "SSL_shutdown", &ok);
    O.SSL_set_options = (uint64_t (*)(ossl_ssl*, uint64_t))resolve(hs, "SSL_set_options", &ok);
    O.SSL_has_pending = (int (*)(const ossl_ssl*))resolve(hs, "SSL_has_pending", &ok);
    O.SSL_get_fd = (int (*)(const ossl_ssl*))resolve(hs, "SSL_get_fd", &ok);
    O.SSL_get_error = (int (*)(const ossl_ssl*, int))resolve(hs, "SSL_get_error", &ok);
    O.SSL_get_verify_result = (long (*)(const ossl_ssl*))resolve(hs, "SSL_get_verify_result", &ok);
    O.SSL_get0_alpn_selected =
        (void (*)(const ossl_ssl*, const unsigned char**, unsigned int*))resolve(hs, "SSL_get0_alpn_selected", &ok);
    O.SSL_select_next_proto =
        (int (*)(unsigned char**, unsigned char*, const unsigned char*, unsigned int,
                 const unsigned char*, unsigned int))resolve(hs, "SSL_select_next_proto", &ok);
    O.BIO_new_mem_buf = (ossl_bio* (*)(const void*, int))resolve(hc, "BIO_new_mem_buf", &ok);
    O.BIO_free = (int (*)(ossl_bio*))resolve(hc, "BIO_free", &ok);
    O.PEM_read_bio_X509 =
        (ossl_x509* (*)(ossl_bio*, ossl_x509**, ossl_pw_cb, void*))resolve(hc, "PEM_read_bio_X509", &ok);
    O.X509_free = (void (*)(ossl_x509*))resolve(hc, "X509_free", &ok);
    O.X509_STORE_add_cert = (int (*)(ossl_x509_store*, ossl_x509*))resolve(hc, "X509_STORE_add_cert", &ok);
    O.PEM_read_bio_PrivateKey =
        (ossl_evp_pkey* (*)(ossl_bio*, ossl_evp_pkey**, ossl_pw_cb, void*))resolve(hc, "PEM_read_bio_PrivateKey", &ok);
    O.EVP_PKEY_free = (void (*)(ossl_evp_pkey*))resolve(hc, "EVP_PKEY_free", &ok);
    O.ERR_get_error = (unsigned long (*)(void))resolve(hc, "ERR_get_error", &ok);
    O.ERR_error_string_n = (void (*)(unsigned long, char*, size_t))resolve(hc, "ERR_error_string_n", &ok);
    O.OpenSSL_version_num = (unsigned long (*)(void))resolve(hc, "OpenSSL_version_num", &ok);
    O.OPENSSL_init_crypto = (int (*)(uint64_t, const void*))resolve(hc, "OPENSSL_init_crypto", &ok);

    /* Never let OpenSSL free its state at process exit (#10349).  Its atexit
     * handler (OPENSSL_cleanup) runs while other threads may still be inside
     * a handshake, read or free: a program returns from `main` with server
     * tasks running (a server blocks forever, so a test or a CLI just exits),
     * and the cleanup frees what those threads use, which aborted with
     * "double free or corruption".  The kernel reclaims the memory anyway.
     * This must be OpenSSL's first initialisation to take effect. */
    if (ok && !O.OPENSSL_init_crypto(LYRIC_OPENSSL_INIT_NO_ATEXIT, NULL)) {
        set_load_err("OpenSSL refused to initialise");
        ok = 0;
    }

    /* Belt-and-suspenders after the versioned-soname load: refuse anything
     * that reports < 3.0.0 (major nibble of the 0xMNNFFPPS version word), so a
     * mislabeled or shimmed library can never drive this 3.x-only ABI view
     * (#6116). */
    if (ok && O.OpenSSL_version_num) {
        unsigned long v = O.OpenSSL_version_num();
        if ((v >> 28) < 3) {
            set_load_err("OpenSSL 3.x required, but the loaded library reports version 0x%lx", v);
            ok = 0;
        }
    }

    g_tls_loaded = ok ? 1 : -1;
}

static int tls_ready(void) {
    pthread_once(&g_tls_once, load_openssl);
    if (g_tls_loaded != 1) {
        /* Surface the one-time (non-thread-local) load failure on THIS
         * thread, so a constructor's NULL return leaves a meaningful
         * lyric_tls_last_error for the caller even when the load ran on
         * another thread (#6115). */
        if (g_load_err[0] != '\0') set_err("%s", g_load_err);
        return 0;
    }
    return 1;
}

int32_t lyric_tls_available(void) {
    return tls_ready() ? 1 : 0;
}

/* Format the current OpenSSL error queue into last_error, prefixed with a
 * caller-supplied context.  Drains the queue. */
static void set_ossl_err(const char* ctx) {
    unsigned long e = O.ERR_get_error ? O.ERR_get_error() : 0;
    if (e == 0) {
        set_err("%s", ctx);
        return;
    }
    char ebuf[160];
    O.ERR_error_string_n(e, ebuf, sizeof(ebuf));
    set_err("%s: %s", ctx, ebuf);
    /* drain the rest of the queue */
    while (O.ERR_get_error() != 0) {
    }
}

/* ── Context wrapper (owns the SSL_CTX + the server ALPN wire list) ────── */

typedef struct {
    ossl_ssl_ctx* ctx;
    int insecure;            /* client: verification disabled */
    unsigned char* alpn_wire; /* server: length-prefixed protocol list */
    unsigned int alpn_len;
    int connected;           /* client: a connection has been made (atomic) */
} lyric_tls_ctx_t;

/* Convert "h2,http/1.1" into the ALPN wire format (each proto: 1 length
 * byte + bytes).  Returns a malloc'd buffer + length via out params, or
 * leaves them NULL/0 when csv is empty.  Returns 0 on success, -1 on a
 * malformed entry (empty or >255 bytes). */
static int build_alpn_wire(const char* csv, unsigned char** out, unsigned int* out_len) {
    *out = NULL;
    *out_len = 0;
    if (!csv || csv[0] == '\0') return 0;
    size_t total = strlen(csv) + 8;
    unsigned char* buf = (unsigned char*)malloc(total);
    if (!buf) return -1;
    unsigned int w = 0;
    const char* p = csv;
    while (*p) {
        const char* comma = strchr(p, ',');
        size_t seg = comma ? (size_t)(comma - p) : strlen(p);
        if (seg == 0 || seg > 255) {
            free(buf);
            return -1;
        }
        buf[w++] = (unsigned char)seg;
        memcpy(buf + w, p, seg);
        w += (unsigned int)seg;
        if (!comma) break;
        p = comma + 1;
    }
    *out = buf;
    *out_len = w;
    return 0;
}

/* Load the FIRST certificate from a PEM block (the leaf); returns NULL on
 * failure.  Used only where a single leaf is all that's needed (standalone
 * PEM validation below) — chain-aware call sites use `read_cert_chain`. */
static ossl_x509* read_cert(const char* pem) {
    ossl_bio* bio = O.BIO_new_mem_buf(pem, -1);
    if (!bio) return NULL;
    ossl_x509* x = O.PEM_read_bio_X509(bio, NULL, NULL, NULL);
    O.BIO_free(bio);
    return x;
}

/* A PEM block may concatenate a leaf certificate with one or more
 * intermediate/CA certificates (a chain bundle, or a multi-anchor CA
 * bundle) — #6125. Max chain depth is bounded to guard against unbounded
 * allocation on malformed/adversarial input; real-world chains are 2-4
 * certs deep. */
#define TLS_MAX_CHAIN_CERTS 16

/* Read every certificate from a PEM block into `out` (caller-owned,
 * `max`-sized array of X509*), in file order.  Returns the count read (0 on
 * failure to read even the first certificate).  Each returned X509* is a
 * fresh reference the caller must eventually X509_free. */
static int read_cert_chain(const char* pem, ossl_x509** out, int max) {
    ossl_bio* bio = O.BIO_new_mem_buf(pem, -1);
    if (!bio) return 0;
    int n = 0;
    while (n < max) {
        ossl_x509* x = O.PEM_read_bio_X509(bio, NULL, NULL, NULL);
        if (!x) break;
        out[n++] = x;
    }
    O.BIO_free(bio);
    return n;
}

static ossl_evp_pkey* read_key(const char* pem) {
    ossl_bio* bio = O.BIO_new_mem_buf(pem, -1);
    if (!bio) return NULL;
    ossl_evp_pkey* k = O.PEM_read_bio_PrivateKey(bio, NULL, NULL, NULL);
    O.BIO_free(bio);
    return k;
}

/* Add every CA in a PEM bundle to a context's trust store (#6125: a
 * multi-anchor CA bundle previously had all but the first anchor silently
 * dropped).  0 / -1. */
static int add_ca(ossl_ssl_ctx* ctx, const char* ca_pem) {
    ossl_x509* chain[TLS_MAX_CHAIN_CERTS];
    int n = read_cert_chain(ca_pem, chain, TLS_MAX_CHAIN_CERTS);
    if (n == 0) {
        set_ossl_err("parse CA certificate");
        return -1;
    }
    ossl_x509_store* store = O.SSL_CTX_get_cert_store(ctx);
    int failed = 0;
    int i;
    for (i = 0; i < n; i++) {
        int rc = O.X509_STORE_add_cert(store, chain[i]);
        O.X509_free(chain[i]); /* store took its own ref */
        if (rc != 1) failed = 1;
    }
    if (failed) {
        set_ossl_err("add CA certificate to trust store");
        return -1;
    }
    return 0;
}

/* Install cert_pem (leaf, optionally followed by intermediate chain certs —
 * #6125) + key_pem (PKCS#8) on a context and verify they match.  0 / -1. */
static int use_identity(ossl_ssl_ctx* ctx, const char* cert_pem, const char* key_pem) {
    ossl_x509* chain[TLS_MAX_CHAIN_CERTS];
    int n = read_cert_chain(cert_pem, chain, TLS_MAX_CHAIN_CERTS);
    if (n == 0) {
        set_ossl_err("parse certificate");
        return -1;
    }
    int rc = O.SSL_CTX_use_certificate(ctx, chain[0]);
    O.X509_free(chain[0]);
    if (rc != 1) {
        int fi;
        for (fi = 1; fi < n; fi++) O.X509_free(chain[fi]);
        set_ossl_err("use certificate");
        return -1;
    }
    int ci;
    for (ci = 1; ci < n; ci++) {
        long arc = O.SSL_CTX_ctrl(ctx, OSSL_SSL_CTRL_CHAIN_CERT, 1, chain[ci]);
        O.X509_free(chain[ci]); /* add1 took its own ref */
        if (arc != 1) {
            int fj;
            for (fj = ci + 1; fj < n; fj++) O.X509_free(chain[fj]);
            set_ossl_err("add intermediate certificate to chain");
            return -1;
        }
    }
    ossl_evp_pkey* key = read_key(key_pem);
    if (!key) {
        set_ossl_err("parse private key (only unencrypted PKCS#8 is supported)");
        return -1;
    }
    rc = O.SSL_CTX_use_PrivateKey(ctx, key);
    O.EVP_PKEY_free(key);
    if (rc != 1) {
        set_ossl_err("use private key");
        return -1;
    }
    if (O.SSL_CTX_check_private_key(ctx) != 1) {
        set_ossl_err("certificate/key mismatch");
        return -1;
    }
    return 0;
}

/* ── Standalone PEM validation (docs/61 §7 item B / issue #6103) ────────
 *
 * Std.TlsHost's native twin needs to validate a certificate / private key
 * PEM block at load time (Certificate.fromPem / Identity.fromPem),
 * matching the dotnet/JVM twins' eager-validation contract, without threading a
 * throwaway SSL_CTX* back to Lyric (raw pointers may not be stored in
 * heap types there). These reuse read_cert/read_key/use_identity — the
 * exact parse path lyric_tls_server_new already exercises — so "does
 * this PEM parse" costs nothing beyond what a real context build would
 * already pay. */
int32_t lyric_tls_validate_cert_pem(const char* cert_pem) {
    if (!tls_ready()) return 0;
    ossl_x509* x = read_cert(cert_pem ? cert_pem : "");
    if (!x) {
        set_ossl_err("parse certificate");
        return 0;
    }
    O.X509_free(x);
    return 1;
}

int32_t lyric_tls_validate_key_pem(const char* key_pem) {
    if (!tls_ready()) return 0;
    ossl_evp_pkey* k = read_key(key_pem ? key_pem : "");
    if (!k) {
        set_ossl_err("parse private key (only unencrypted PKCS#8 is supported)");
        return 0;
    }
    O.EVP_PKEY_free(k);
    return 1;
}

int32_t lyric_tls_validate_identity_pem(const char* cert_pem, const char* key_pem) {
    if (!tls_ready()) return 0;
    /* A throwaway context purely to drive use_identity's
     * SSL_CTX_check_private_key call — the only certificate/key-match
     * primitive the OpenSSL API exposes. Freed immediately; nothing
     * escapes this function. */
    ossl_ssl_ctx* ctx = O.SSL_CTX_new(O.TLS_server_method());
    if (!ctx) {
        set_ossl_err("create validation context");
        return 0;
    }
    int rc = use_identity(ctx, cert_pem ? cert_pem : "", key_pem ? key_pem : "");
    O.SSL_CTX_free(ctx);
    return rc == 0 ? 1 : 0;
}

static int set_min_version(ossl_ssl_ctx* ctx, int32_t min_version) {
    long v = (min_version >= 13) ? OSSL_TLS1_3_VERSION : OSSL_TLS1_2_VERSION;
    if (O.SSL_CTX_ctrl(ctx, OSSL_SSL_CTRL_SET_MIN_PROTO_VERSION, v, NULL) != 1) {
        set_ossl_err("set minimum TLS version");
        return -1;
    }
    return 0;
}

/* ── Client ───────────────────────────────────────────────────────────── */

/* Shared body for lyric_tls_client_new / lyric_tls_client_new_additive
 * (docs/61 §3.2; N9.4, issue #6105).  `additive` == 0 reproduces
 * lyric_tls_client_new's original, unchanged behaviour exactly (non-empty
 * ca_pem PINS trust exclusively to it; empty ca_pem falls back to the
 * system default paths).  `additive` != 0 loads the system default trust
 * paths UNCONDITIONALLY and then adds ca_pem on top of the same
 * SSL_CTX-owned X509_STORE — a chain valid against either set verifies —
 * and requires a non-empty ca_pem (there is nothing to add otherwise). */
static void* client_new_impl(const char* ca_pem, int32_t min_version, int32_t insecure, int additive) {
    if (!tls_ready()) return NULL;
    ossl_ssl_ctx* ctx = O.SSL_CTX_new(O.TLS_client_method());
    if (!ctx) {
        set_ossl_err("create client TLS context");
        return NULL;
    }
    /* TLS 1.2 floor (docs/61 §3/§5.1); `min_version` 13 pins TLS 1.3. */
    if (set_min_version(ctx, min_version) != 0) {
        O.SSL_CTX_free(ctx);
        return NULL;
    }
    if (insecure) {
        O.SSL_CTX_set_verify(ctx, OSSL_SSL_VERIFY_NONE, NULL);
    } else {
        O.SSL_CTX_set_verify(ctx, OSSL_SSL_VERIFY_PEER, NULL);
        int have_ca = ca_pem && ca_pem[0] != '\0';
        if (additive) {
            if (!have_ca) {
                set_err("additive client context requires a non-empty ca_pem");
                O.SSL_CTX_free(ctx);
                return NULL;
            }
            if (O.SSL_CTX_set_default_verify_paths(ctx) != 1) {
                set_ossl_err("load system trust store");
                O.SSL_CTX_free(ctx);
                return NULL;
            }
            if (add_ca(ctx, ca_pem) != 0) {
                O.SSL_CTX_free(ctx);
                return NULL;
            }
        } else if (have_ca) {
            if (add_ca(ctx, ca_pem) != 0) {
                O.SSL_CTX_free(ctx);
                return NULL;
            }
        } else {
            /* system trust: default paths + SSL_CERT_FILE / SSL_CERT_DIR */
            if (O.SSL_CTX_set_default_verify_paths(ctx) != 1) {
                set_ossl_err("load system trust store");
                O.SSL_CTX_free(ctx);
                return NULL;
            }
        }
    }
    lyric_tls_ctx_t* w = (lyric_tls_ctx_t*)calloc(1, sizeof(lyric_tls_ctx_t));
    if (!w) {
        O.SSL_CTX_free(ctx);
        set_err("out of memory");
        return NULL;
    }
    w->ctx = ctx;
    w->insecure = insecure ? 1 : 0;
    return w;
}

void* lyric_tls_client_new(const char* ca_pem, int32_t min_version, int32_t insecure) {
    return client_new_impl(ca_pem, min_version, insecure, 0);
}

/* ADDITIVE client context (docs/61 §3.2 `withCaCertificate`): system
 * default trust paths PLUS `ca_pem`, both live in the same X509_STORE — a
 * chain valid against either set verifies.  Contrast with
 * lyric_tls_client_new's non-empty-ca_pem case, which pins trust
 * EXCLUSIVELY to `ca_pem` (docs/61 §3.2 `withExclusiveCaCertificate`).
 * `ca_pem` must be non-empty.  Returns a context handle, or NULL
 * (last_error set).  Free with lyric_tls_ctx_free. */
void* lyric_tls_client_new_additive(const char* ca_pem, int32_t min_version, int32_t insecure) {
    return client_new_impl(ca_pem, min_version, insecure, 1);
}

int32_t lyric_tls_client_set_identity(void* client_ctx, const char* cert_pem, const char* key_pem) {
    if (!tls_ready() || !client_ctx) return -1;
    lyric_tls_ctx_t* w = (lyric_tls_ctx_t*)client_ctx;
    if (__atomic_load_n(&w->connected, __ATOMIC_ACQUIRE)) {
        set_err("a client identity must be set before the context's first connection");
        return -1;
    }
    return use_identity(w->ctx, cert_pem ? cert_pem : "", key_pem ? key_pem : "") == 0 ? 0 : -1;
}

/* SSL_MODE_AUTO_RETRY is off for every connection: with it, a blocking SSL_read
 * that meets a post-handshake message (a TLS 1.3 session ticket, a KeyUpdate)
 * goes on to wait for the next record while still inside the call, which would
 * keep the connection lock from a writer for as long as the peer stays quiet.
 * Without it SSL_read returns WANT_READ and the read loop waits for the socket
 * outside the lock. */
static void tls_no_auto_retry(ossl_ssl* ssl) {
    O.SSL_ctrl(ssl, 78 /* SSL_CTRL_CLEAR_MODE */, 4 /* SSL_MODE_AUTO_RETRY */, NULL);
}

/* The handle the Lyric side holds for a TLS connection: the SSL object and the
 * lock that serializes calls on it.  An HTTP/2 server reads a connection on one
 * thread (its reader task) while another writes it (its connection task), and
 * OpenSSL's SSL object is not safe for that: SSL_read can itself write (a TLS
 * 1.3 KeyUpdate answer) and both directions share state.  Every SSL_read,
 * SSL_write and SSL_shutdown on one connection therefore runs under that
 * connection's lock.  The lock is never held while waiting for the peer to send
 * more than one record: a blocking read first waits for the socket outside the
 * lock (tls_wait_readable) and the connection runs without SSL_MODE_AUTO_RETRY,
 * so SSL_read returns after a post-handshake message instead of blocking for
 * the next record. */
typedef struct {
    ossl_ssl* ssl;
    pthread_mutex_t lock;
} tls_conn;

static void tls_lock(tls_conn* c) { pthread_mutex_lock(&c->lock); }
static void tls_unlock(tls_conn* c) { pthread_mutex_unlock(&c->lock); }

/* Takes ownership of `ssl`; NULL (with the SSL object freed) when the handle
 * cannot be allocated. */
static tls_conn* tls_wrap(ossl_ssl* ssl) {
    tls_conn* c = (tls_conn*)calloc(1, sizeof *c);
    if (!c) {
        set_err("out of memory");
        O.SSL_free(ssl);
        return NULL;
    }
    c->ssl = ssl;
    pthread_mutex_init(&c->lock, NULL);
    return c;
}

/* The client handshake; `bounded` makes it honour `deadline_ns`/`wake_fd`
 * over a socket switched to non-blocking for the duration.  *status is a
 * LYRIC_BOUNDED_* code. */
static void* client_connect_impl(void* client_ctx, int32_t fd, const char* sni_host, const char* alpn_csv,
                                 int bounded, int64_t deadline_ns, int32_t wake_fd, int32_t* status) {
    *status = LYRIC_BOUNDED_ERROR;
    if (!tls_ready() || !client_ctx) return NULL;
    lyric_tls_ctx_t* w = (lyric_tls_ctx_t*)client_ctx;
    __atomic_store_n(&w->connected, 1, __ATOMIC_RELEASE);
    ossl_ssl* ssl = O.SSL_new(w->ctx);
    if (ssl) tls_no_auto_retry(ssl);
    if (!ssl) {
        set_ossl_err("create client TLS connection");
        return NULL;
    }
    sock_set_options(fd);
    if (O.SSL_set_fd(ssl, fd) != 1) {
        set_ossl_err("bind socket to TLS connection");
        O.SSL_free(ssl);
        return NULL;
    }
    /* Hostname verification is hard-wired on for every non-insecure client
     * connection (docs/61 §7 item 3).  FAIL CLOSED: with verification enabled
     * and no host to verify against, refuse the connect rather than silently
     * downgrading to chain-only validation (the #6109 MITM-adjacent hole — the
     * native sibling of the dotnet #5950 fix).  Only the insecure override may
     * skip SSL_set1_host. */
    int has_host = sni_host && sni_host[0] != '\0';
    if (!w->insecure && !has_host) {
        set_err("hostname verification is enabled but no host was provided to "
                "verify against; refusing to connect (use the insecure override "
                "to disable verification)");
        O.SSL_free(ssl);
        return NULL;
    }
    if (has_host) {
        /* SNI is sent on every named connection. */
        O.SSL_ctrl(ssl, OSSL_SSL_CTRL_SET_TLSEXT_HOSTNAME,
                   OSSL_TLSEXT_NAMETYPE_host_name, (void*)sni_host);
        if (!w->insecure) {
            if (O.SSL_set1_host(ssl, sni_host) != 1) {
                set_ossl_err("set verification hostname");
                O.SSL_free(ssl);
                return NULL;
            }
        }
    }
    unsigned char* wire = NULL;
    unsigned int wire_len = 0;
    if (build_alpn_wire(alpn_csv, &wire, &wire_len) != 0) {
        set_err("malformed ALPN protocol list");
        O.SSL_free(ssl);
        return NULL;
    }
    if (wire) {
        O.SSL_set_alpn_protos(ssl, wire, wire_len);
        free(wire);
    }
    if (bounded && set_nonblocking(fd, 1) != 0) {
        O.SSL_free(ssl);
        return NULL;
    }
    for (;;) {
        errno = 0;
        sigpipe_guard guard;
        sigpipe_block(&guard);
        int connect_rc = O.SSL_connect(ssl);
        sigpipe_unblock(&guard);
        if (connect_rc == 1) break;
        int saved_errno = errno;
        int err = O.SSL_get_error(ssl, connect_rc);
        int wants = err == OSSL_SSL_ERROR_WANT_READ || err == OSSL_SSL_ERROR_WANT_WRITE;
        if (bounded && wants) {
            int st = bounded_wait(fd, err == OSSL_SSL_ERROR_WANT_READ ? POLLIN : POLLOUT, deadline_ns, wake_fd,
                                  "TLS handshake");
            if (st == LYRIC_BOUNDED_OK) continue;
            *status = st;
        } else if (wants && is_timeout_errno(saved_errno)) {
            /* A socket timeout (lyric_sock_set_timeouts) on a blocking fd. */
            set_err("TLS handshake: timed out");
        } else {
            set_ossl_err("TLS handshake");
        }
        O.SSL_free(ssl);
        if (bounded) set_nonblocking_quiet(fd, 0);
        return NULL;
    }
    if (bounded && set_nonblocking(fd, 0) != 0) {
        O.SSL_free(ssl);
        return NULL;
    }
    if (!w->insecure) {
        long vr = O.SSL_get_verify_result(ssl);
        if (vr != OSSL_X509_V_OK) {
            set_err("certificate verification failed (code %ld)", vr);
            O.SSL_free(ssl);
            return NULL;
        }
    }
    *status = LYRIC_BOUNDED_OK;
    return tls_wrap(ssl);
}

void* lyric_tls_client_connect(void* client_ctx, int32_t fd, const char* sni_host, const char* alpn_csv) {
    int32_t status;
    return client_connect_impl(client_ctx, fd, sni_host, alpn_csv, 0, 0, -1, &status);
}

void* lyric_tls_client_connect_bounded(void* client_ctx, int32_t fd, const char* sni_host, const char* alpn_csv,
                                       int64_t deadline_ns, int32_t wake_fd, int32_t* status) {
    return client_connect_impl(client_ctx, fd, sni_host, alpn_csv, 1, deadline_ns, wake_fd, status);
}

/* ── Server ───────────────────────────────────────────────────────────── */

/* ALPN selection core, factored out of the OpenSSL callback so the
 * CVE-2024-5535 guard is directly unit-testable (lyric_tls_test.c).  Returns 1
 * and sets the out/outlen pointers when a protocol is negotiated, 0 otherwise.
 *
 * CVE-2024-5535: on OpenSSL < 3.0.14 / 3.1.6 / 3.2.2 / 3.3.1, passing an EMPTY
 * client protocol list (`inlen == 0`) into SSL_select_next_proto triggers an
 * out-of-bounds read that returns a bogus pointer into the SERVER's own list.
 * Guard the empty/NULL client list here and never call into OpenSSL for it.
 * Not `static`: exposed (unadvertised, no public header decl) so the seam's own
 * test can drive the inlen==0 path directly under ASan. */
int lyric_tls_alpn_pick(const unsigned char* server_wire, unsigned int server_len,
                        const unsigned char* in, unsigned int inlen,
                        const unsigned char** out, unsigned char* outlen) {
    if (!server_wire || server_len == 0) return 0;
    if (!in || inlen == 0) return 0; /* CVE-2024-5535 empty-client-list guard */
    if (O.SSL_select_next_proto((unsigned char**)out, outlen, server_wire, server_len, in, inlen) == 1) {
        return 1; /* OPENSSL_NPN_NEGOTIATED */
    }
    return 0; /* no overlap */
}

static int server_alpn_select(ossl_ssl* ssl, const unsigned char** out, unsigned char* outlen,
                              const unsigned char* in, unsigned int inlen, void* arg) {
    (void)ssl;
    lyric_tls_ctx_t* w = (lyric_tls_ctx_t*)arg;
    if (!w) return OSSL_SSL_TLSEXT_ERR_NOACK;
    /* Server preference order wins: server list is the "preferred" arg. */
    if (lyric_tls_alpn_pick(w->alpn_wire, w->alpn_len, in, inlen, out, outlen)) {
        return OSSL_SSL_TLSEXT_ERR_OK;
    }
    return OSSL_SSL_TLSEXT_ERR_NOACK; /* no protocol negotiated: proceed without ALPN */
}

void* lyric_tls_server_new(const char* cert_pem, const char* key_pem,
                           int32_t min_version, const char* client_ca_pem,
                           int32_t require_client_cert, const char* alpn_csv) {
    if (!tls_ready()) return NULL;
    if (!cert_pem || cert_pem[0] == '\0' || !key_pem || key_pem[0] == '\0') {
        set_err("server identity requires both a certificate and a private key");
        return NULL;
    }
    ossl_ssl_ctx* ctx = O.SSL_CTX_new(O.TLS_server_method());
    if (!ctx) {
        set_ossl_err("create server TLS context");
        return NULL;
    }
    if (set_min_version(ctx, min_version) != 0 ||
        use_identity(ctx, cert_pem, key_pem) != 0) {
        O.SSL_CTX_free(ctx);
        return NULL;
    }
    /* Mutual TLS: pin client trust to client_ca_pem and (optionally) require
     * a certificate.  Refusing to fall back to the system trust store when a
     * client cert is required but no CA is pinned is a Lyric-layer guard
     * (Std.TcpHost.validateServerConfig, #6042); the seam verifies only
     * against the anchors it is given. */
    if (client_ca_pem && client_ca_pem[0] != '\0') {
        if (add_ca(ctx, client_ca_pem) != 0) {
            O.SSL_CTX_free(ctx);
            return NULL;
        }
        int mode = OSSL_SSL_VERIFY_PEER;
        if (require_client_cert) mode |= OSSL_SSL_VERIFY_FAIL_IF_NO_PEER_CERT;
        O.SSL_CTX_set_verify(ctx, mode, NULL);
    }
    lyric_tls_ctx_t* w = (lyric_tls_ctx_t*)calloc(1, sizeof(lyric_tls_ctx_t));
    if (!w) {
        O.SSL_CTX_free(ctx);
        set_err("out of memory");
        return NULL;
    }
    w->ctx = ctx;
    if (build_alpn_wire(alpn_csv, &w->alpn_wire, &w->alpn_len) != 0) {
        set_err("malformed ALPN protocol list");
        O.SSL_CTX_free(ctx);
        free(w);
        return NULL;
    }
    if (w->alpn_wire) {
        O.SSL_CTX_set_alpn_select_cb(ctx, server_alpn_select, w);
    }
    return w;
}

void* lyric_tls_server_accept(void* server_ctx, int32_t fd) {
    if (!tls_ready() || !server_ctx) return NULL;
    lyric_tls_ctx_t* w = (lyric_tls_ctx_t*)server_ctx;
    ossl_ssl* ssl = O.SSL_new(w->ctx);
    if (ssl) {
        tls_no_auto_retry(ssl);
        /* A client that half-closes its end of the socket without a TLS
         * close_notify (a request sent, then the write side shut) is read as a
         * clean end of input, as on the dotnet and JVM transports: with the
         * default, OpenSSL 3 reports an error and then refuses to write the
         * response still owed (SSL_OP_IGNORE_UNEXPECTED_EOF). */
        O.SSL_set_options(ssl, 0x80 /* SSL_OP_IGNORE_UNEXPECTED_EOF */);
    }
    if (!ssl) {
        set_ossl_err("create server TLS connection");
        return NULL;
    }
    sock_set_options(fd);
    if (O.SSL_set_fd(ssl, fd) != 1) {
        set_ossl_err("bind socket to TLS connection");
        O.SSL_free(ssl);
        return NULL;
    }
    errno = 0;
    sigpipe_guard guard;
    sigpipe_block(&guard);
    int accept_rc = O.SSL_accept(ssl);
    sigpipe_unblock(&guard);
    if (accept_rc != 1) {
        /* A socket timeout (lyric_sock_set_timeouts) makes the underlying
         * recv/send fail with EAGAIN, which is still in errno here (it was
         * cleared just before SSL_accept). */
        if (is_timeout_errno(errno)) {
            set_err("TLS handshake: timed out");
        } else {
            set_ossl_err("TLS handshake");
        }
        O.SSL_free(ssl);
        return NULL;
    }
    return tls_wrap(ssl);
}

/* ── Shared connection I/O ────────────────────────────────────────────── */

/* Waits, without holding the connection lock, until the socket has bytes for
 * SSL_read to consume, bounded by the socket's receive timeout.  1 when a read
 * may proceed (data buffered inside OpenSSL counts), 0 on the timeout, -1 on a
 * poll failure (last_error set). */
static int tls_wait_fd(tls_conn* c, short events) {
    if (events == POLLIN) {
        tls_lock(c);
        int buffered = O.SSL_has_pending(c->ssl);
        tls_unlock(c);
        if (buffered) return 1;
    }
    int fd = O.SSL_get_fd(c->ssl);
    if (fd < 0) return 1;
    int timeout_ms = -1;
    struct timeval tv;
    socklen_t len = (socklen_t)sizeof tv;
    if (getsockopt(fd, SOL_SOCKET, events == POLLIN ? SO_RCVTIMEO : SO_SNDTIMEO, &tv, &len) == 0 &&
        (tv.tv_sec != 0 || tv.tv_usec != 0)) {
        int64_t ms = (int64_t)tv.tv_sec * 1000 + (tv.tv_usec + 999) / 1000;
        timeout_ms = ms > 2147483647 ? 2147483647 : (int)ms;
    }
    struct pollfd p;
    for (;;) {
        p.fd = fd;
        p.events = events;
        p.revents = 0;
        int rc = poll(&p, 1, timeout_ms);
        if (rc > 0) return 1;
        if (rc == 0) return 0;
        if (errno == EINTR) continue;
        set_err("TLS %s: poll: %s", events == POLLIN ? "read" : "write", strerror(errno));
        return -1;
    }
}

static int tls_wait_readable(tls_conn* c) { return tls_wait_fd(c, POLLIN); }

/* The read loop.  `bounded` means `fd` is non-blocking and a WANT_* waits on
 * it within the limits; otherwise the fd blocks and a WANT_* with EAGAIN is
 * its socket timeout.  Returns the count, 0 at a clean close, or -1 with
 * *status set (LYRIC_BOUNDED_ERROR, _DEADLINE or _INTERRUPTED). */
static int64_t tls_read_impl(tls_conn* c, uint8_t* buf, int64_t n, int bounded, int fd, int64_t deadline_ns,
                             int32_t wake_fd, int32_t* status) {
    ossl_ssl* ssl = c->ssl;
    int want = (n > 0x7fffffff) ? 0x7fffffff : (int)n;
    *status = LYRIC_BOUNDED_ERROR;
    for (;;) {
        if (!bounded) {
            int ready = tls_wait_readable(c);
            if (ready == 0) {
                set_err("TLS read: timed out");
                return -1;
            }
            if (ready < 0) return -1;
        }
        errno = 0;
        sigpipe_guard guard;
        sigpipe_block(&guard);
        tls_lock(c);
        /* A blocking fd would hold the connection lock while a partly received
         * record is completed, stalling writers on the same connection (an h2
         * server answering while its reader waits). Read non-blocking instead,
         * under the lock only, and wait for the rest outside it. The mode is
         * changed and restored under the lock, so a writer never sees it. */
        int sock = bounded ? -1 : O.SSL_get_fd(ssl);
        int flipped = 0;
        if (sock >= 0) {
            int fl = fcntl(sock, F_GETFL);
            if (fl >= 0 && !(fl & O_NONBLOCK) && fcntl(sock, F_SETFL, fl | O_NONBLOCK) == 0) flipped = 1;
        }
        int r = O.SSL_read(ssl, buf, want);
        int saved_errno = errno;
        int err = r > 0 ? 0 : O.SSL_get_error(ssl, r);
        if (flipped) set_nonblocking_quiet(sock, 0);
        tls_unlock(c);
        sigpipe_unblock(&guard);
        if (r > 0) return (int64_t)r;
        if (err == OSSL_SSL_ERROR_ZERO_RETURN) return 0; /* clean close_notify */
        if (err == OSSL_SSL_ERROR_WANT_READ || err == OSSL_SSL_ERROR_WANT_WRITE) {
            if (flipped) {
                int ready = tls_wait_fd(c, err == OSSL_SSL_ERROR_WANT_READ ? POLLIN : POLLOUT);
                if (ready == 0) {
                    set_err("TLS read: timed out");
                    return -1;
                }
                if (ready < 0) return -1;
                continue;
            }
            if (bounded) {
                int st = bounded_wait(fd, err == OSSL_SSL_ERROR_WANT_READ ? POLLIN : POLLOUT, deadline_ns, wake_fd,
                                      "TLS read");
                if (st == LYRIC_BOUNDED_OK) continue;
                *status = st;
                return -1;
            }
            /* On a blocking fd a WANT_* with EAGAIN is a socket timeout, not
             * a retryable condition: retrying would wait forever. */
            if (is_timeout_errno(saved_errno)) {
                set_err("TLS read: timed out");
                return -1;
            }
            continue;
        }
        set_ossl_err("TLS read");
        return -1;
    }
}

int64_t lyric_tls_read(void* conn, uint8_t* buf, int64_t n) {
    if (!conn || n <= 0) return 0;
    int32_t status;
    return tls_read_impl((tls_conn*)conn, buf, n, 0, -1, 0, -1, &status);
}

/* The write loop, with tls_read_impl's `bounded` convention.  Returns `n`,
 * or -1 with *status set. */
static int64_t tls_write_impl(tls_conn* c, const uint8_t* buf, int64_t n, int bounded, int fd,
                              int64_t deadline_ns, int32_t wake_fd, int32_t* status) {
    ossl_ssl* ssl = c->ssl;
    *status = LYRIC_BOUNDED_ERROR;
    int64_t off = 0;
    while (off < n) {
        int64_t remaining = n - off;
        int chunk = (remaining > 0x7fffffff) ? 0x7fffffff : (int)remaining;
        errno = 0;
        sigpipe_guard guard;
        sigpipe_block(&guard);
        tls_lock(c);
        int w = O.SSL_write(ssl, buf + off, chunk);
        int saved_errno = errno;
        int err = w > 0 ? 0 : O.SSL_get_error(ssl, w);
        tls_unlock(c);
        sigpipe_unblock(&guard);
        if (w > 0) {
            off += w;
            continue;
        }
        if (err == OSSL_SSL_ERROR_WANT_READ || err == OSSL_SSL_ERROR_WANT_WRITE) {
            if (bounded) {
                /* The retry passes the same buffer and length, as SSL_write
                 * requires after a WANT_*. */
                int st = bounded_wait(fd, err == OSSL_SSL_ERROR_WANT_READ ? POLLIN : POLLOUT, deadline_ns, wake_fd,
                                      "TLS write");
                if (st == LYRIC_BOUNDED_OK) continue;
                *status = st;
                return -1;
            }
            if (is_timeout_errno(saved_errno)) {
                set_err("TLS write: timed out");
                return -1;
            }
            continue;
        }
        set_ossl_err("TLS write");
        return -1;
    }
    return n;
}

int64_t lyric_tls_write(void* conn, const uint8_t* buf, int64_t n) {
    if (!conn) return -1;
    if (n <= 0) return 0;
    int32_t status;
    return tls_write_impl((tls_conn*)conn, buf, n, 0, -1, 0, -1, &status);
}

/* TLS counterparts of lyric_sock_read_bytes/lyric_sock_write_bytes above
 * (same LyricList[Byte] bridging rationale). */
LyricList* lyric_tls_read_bytes(void* conn, int64_t max_bytes, int32_t* ok) {
    LyricList* list = lyric_list_new(0);
    if (max_bytes <= 0) {
        *ok = 1;
        return list;
    }
    uint8_t* buf = (uint8_t*)malloc((size_t)max_bytes);
    if (!buf) {
        set_err("out of memory");
        *ok = 0;
        return list;
    }
    int64_t n = lyric_tls_read(conn, buf, max_bytes);
    if (n < 0) {
        free(buf);
        *ok = 0;
        return list;
    }
    for (int64_t i = 0; i < n; i++) {
        lyric_list_push(list, (int64_t)buf[i]);
    }
    free(buf);
    *ok = 1;
    return list;
}

int64_t lyric_tls_write_bytes(void* conn, void* bytes_list) {
    LyricList* list = (LyricList*)bytes_list;
    int64_t n = list ? list->len : 0;
    if (n <= 0) return 0;
    uint8_t* buf = (uint8_t*)malloc((size_t)n);
    if (!buf) {
        set_err("out of memory");
        return -1;
    }
    for (int64_t i = 0; i < n; i++) {
        buf[i] = (uint8_t)(list->data[i] & 0xff);
    }
    int64_t rc = lyric_tls_write(conn, buf, n);
    free(buf);
    return rc;
}

LyricList* lyric_tls_read_bytes_bounded(void* conn, int32_t fd, int64_t max_bytes, int64_t deadline_ns,
                                        int32_t wake_fd, int32_t* status) {
    LyricList* list = lyric_list_new(0);
    if (!conn || max_bytes <= 0) {
        *status = LYRIC_BOUNDED_OK;
        return list;
    }
    uint8_t* buf = (uint8_t*)malloc((size_t)max_bytes);
    if (!buf) {
        set_err("out of memory");
        *status = LYRIC_BOUNDED_ERROR;
        return list;
    }
    if (set_nonblocking(fd, 1) != 0) {
        free(buf);
        *status = LYRIC_BOUNDED_ERROR;
        return list;
    }
    int32_t st = LYRIC_BOUNDED_ERROR;
    int64_t n = tls_read_impl((tls_conn*)conn, buf, max_bytes, 1, fd, deadline_ns, wake_fd, &st);
    if (n < 0) {
        set_nonblocking_quiet(fd, 0);
        free(buf);
        *status = st;
        return list;
    }
    if (set_nonblocking(fd, 0) != 0) {
        free(buf);
        *status = LYRIC_BOUNDED_ERROR;
        return list;
    }
    for (int64_t i = 0; i < n; i++) {
        lyric_list_push(list, (int64_t)buf[i]);
    }
    free(buf);
    *status = LYRIC_BOUNDED_OK;
    return list;
}

int32_t lyric_tls_write_bytes_bounded(void* conn, int32_t fd, void* bytes_list, int64_t deadline_ns,
                                      int32_t wake_fd) {
    LyricList* list = (LyricList*)bytes_list;
    int64_t n = list ? list->len : 0;
    if (!conn) {
        set_err("TLS write: no connection");
        return LYRIC_BOUNDED_ERROR;
    }
    if (n <= 0) return LYRIC_BOUNDED_OK;
    uint8_t* buf = (uint8_t*)malloc((size_t)n);
    if (!buf) {
        set_err("out of memory");
        return LYRIC_BOUNDED_ERROR;
    }
    for (int64_t i = 0; i < n; i++) {
        buf[i] = (uint8_t)(list->data[i] & 0xff);
    }
    if (set_nonblocking(fd, 1) != 0) {
        free(buf);
        return LYRIC_BOUNDED_ERROR;
    }
    int32_t st = LYRIC_BOUNDED_ERROR;
    int64_t rc = tls_write_impl((tls_conn*)conn, buf, n, 1, fd, deadline_ns, wake_fd, &st);
    free(buf);
    if (rc < 0) {
        set_nonblocking_quiet(fd, 0);
        return st;
    }
    return set_nonblocking(fd, 0) == 0 ? LYRIC_BOUNDED_OK : LYRIC_BOUNDED_ERROR;
}

int32_t lyric_tls_alpn(void* conn, char* out, int32_t out_cap) {
    if (!conn || !out || out_cap <= 0) return 0;
    ossl_ssl* ssl = ((tls_conn*)conn)->ssl;
    const unsigned char* data = NULL;
    unsigned int len = 0;
    O.SSL_get0_alpn_selected(ssl, &data, &len);
    if (!data || len == 0) {
        out[0] = '\0';
        return 0;
    }
    unsigned int copy = len;
    if (copy > (unsigned int)(out_cap - 1)) copy = (unsigned int)(out_cap - 1);
    memcpy(out, data, copy);
    out[copy] = '\0';
    return (int32_t)copy;
}

void lyric_tls_shutdown(void* conn) {
    if (!conn) return;
    sigpipe_guard guard;
    sigpipe_block(&guard);
    tls_conn* c = (tls_conn*)conn;
    tls_lock(c);
    O.SSL_shutdown(c->ssl);
    tls_unlock(c);
    sigpipe_unblock(&guard);
}

void lyric_tls_free(void* conn) {
    if (!conn) return;
    tls_conn* c = (tls_conn*)conn;
    O.SSL_free(c->ssl);
    pthread_mutex_destroy(&c->lock);
    free(c);
}

void lyric_tls_ctx_free(void* ctx) {
    if (!ctx) return;
    lyric_tls_ctx_t* w = (lyric_tls_ctx_t*)ctx;
    if (w->ctx) O.SSL_CTX_free(w->ctx);
    if (w->alpn_wire) free(w->alpn_wire);
    free(w);
}

/* ── LyricString-returning conveniences (issue #6103 item C) ───────────
 *
 * See the lyric_rt.h declarations: these exist purely so the
 * `_kernel_native/` Lyric twin never has to malloc/free a scratch C
 * buffer just to read a diagnostic or the negotiated ALPN protocol back
 * as a Lyric String. */
LyricString* lyric_tls_last_error_string(void) {
    char buf[256];
    int32_t n = lyric_tls_last_error(buf, (int32_t)sizeof(buf));
    return lyric_string_from_literal((const uint8_t*)buf, (int64_t)n);
}

LyricString* lyric_tls_alpn_string(void* conn) {
    char buf[256];
    int32_t n = lyric_tls_alpn(conn, buf, (int32_t)sizeof(buf));
    return lyric_string_from_literal((const uint8_t*)buf, (int64_t)n);
}
