/* lyric_tls_test.c — loopback tests for the native TCP + TLS transport seam:
 * lyric_tls.c over OpenSSL (epic #5874 phase 5, issue #5890), and on Windows
 * lyric_sock_win32.c and lyric_tls_win32.c over Winsock and Schannel (D209).
 *
 * Run via `make -C lyric-rt test` (and, with -fsanitize=address, the
 * lyric_tls_test_asan variant, so a leaked SSL_CTX/SSL/fd fails the run).
 * Each TLS scenario drives a genuine client<->server handshake over a
 * loopback socket on two threads with an embedded test PKI (an EC CA, a
 * `localhost`/127.0.0.1 server leaf, and a client leaf), exercising: plain
 * byte round-trip, server-auth TLS + ALPN negotiation, mutual TLS accept,
 * mutual TLS reject (client presents no certificate), hostname-verification
 * rejection, and the insecure-skip-verify override.
 *
 * If OpenSSL 3.x cannot be dlopen'd (a build environment without libssl),
 * the TLS scenarios are skipped with a printed notice and the process still
 * exits 0 — the honest boundary, never a silent pass of untested code.
 * Schannel is always present on Windows.
 */
#if defined(__linux__)
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
#endif

#include "lyric_rt.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if !defined(_WIN32)
#include <netdb.h>
#include <pthread.h>
#include <signal.h>
#include <time.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
#else
/* Keeps windows.h from pulling in rpcndr.h, whose `small` macro breaks ordinary names. */
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#endif

#if !defined(_WIN32)
/* Internal seam helper (no public header decl); driven directly here to
 * exercise the CVE-2024-5535 empty-client-list guard (#6114).  Schannel
 * negotiates ALPN itself, so the Windows seam has no such helper. */
extern int lyric_tls_alpn_pick(const unsigned char* server_wire, unsigned int server_len,
                               const unsigned char* in, unsigned int inlen,
                               const unsigned char** out, unsigned char* outlen);
#endif

static int failures = 0;

#define CHECK(cond)                                                        \
    do {                                                                   \
        if (!(cond)) {                                                     \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                    \
        }                                                                  \
    } while (0)

/* ── Embedded test PKI (generated offline with `openssl`; see the PR) ──── */

static const char CA_CRT[] =
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBiDCCAS2gAwIBAgIUa+UpO+C7R20rI5EBFHE/liAYeiswCgYIKoZIzj0EAwIw\n"
    "GDEWMBQGA1UEAwwNTHlyaWMgVGVzdCBDQTAgFw0yNjA3MTgxOTQ2MjRaGA8yMTI2\n"
    "MDYyNDE5NDYyNFowGDEWMBQGA1UEAwwNTHlyaWMgVGVzdCBDQTBZMBMGByqGSM49\n"
    "AgEGCCqGSM49AwEHA0IABOsG7U338C1RcPt/OL4O3ounT3ygztqag26oIgpLYCA5\n"
    "HVYYjOlEEKjUGJhBGcXzw0jpRQDMFCJGHtOMVcJ/enCjUzBRMB0GA1UdDgQWBBSU\n"
    "EMVcBV+x/jMMGEnxGJYtMHl6yTAfBgNVHSMEGDAWgBSUEMVcBV+x/jMMGEnxGJYt\n"
    "MHl6yTAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0kAMEYCIQCCOWeAOliu\n"
    "Xj1/18e9zSHEUq+gjgwtWl5N/aGfwUIsqAIhAJ50wTwnR+83mTgInxVGy7Jbua7a\n"
    "bc4iHgt6W2u9CR9k\n"
    "-----END CERTIFICATE-----\n";

static const char SERVER_CRT[] =
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBjjCCATSgAwIBAgIUdUB+lVYMzv9aImIC8blgtl9VikEwCgYIKoZIzj0EAwIw\n"
    "GDEWMBQGA1UEAwwNTHlyaWMgVGVzdCBDQTAgFw0yNjA3MTgxOTQ2MjRaGA8yMTI2\n"
    "MDYyNDE5NDYyNFowFDESMBAGA1UEAwwJbG9jYWxob3N0MFkwEwYHKoZIzj0CAQYI\n"
    "KoZIzj0DAQcDQgAEMo21Zj5ZUUrALT8gSA1nupzAxi9RYgD41XgYmknmSNxY5hpa\n"
    "02KW7RjFrZYho3FjQwjhf+QssXdneFf+uIJiY6NeMFwwGgYDVR0RBBMwEYIJbG9j\n"
    "YWxob3N0hwR/AAABMB0GA1UdDgQWBBTv8kqnlNk2k2rm+6j+DL471IR2/jAfBgNV\n"
    "HSMEGDAWgBSUEMVcBV+x/jMMGEnxGJYtMHl6yTAKBggqhkjOPQQDAgNIADBFAiEA\n"
    "wQM23cqOw7M0G8ThjJ8aDDzfAJmgHM2/T4mfv0c1c9MCIHUelTrjNTDDiDCXjI3F\n"
    "LXnijJTPgm/DrWzfDHoMzD2l\n"
    "-----END CERTIFICATE-----\n";

static const char SERVER_KEY[] =
    "-----BEGIN PRIVATE KEY-----\n"
    "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgiqxrZ6ywX4KddmSt\n"
    "rmk/qY9bMTRjkRmANXEUmf9UUiGhRANCAAQyjbVmPllRSsAtPyBIDWe6nMDGL1Fi\n"
    "APjVeBiaSeZI3FjmGlrTYpbtGMWtliGjcWNDCOF/5Cyxd2d4V/64gmJj\n"
    "-----END PRIVATE KEY-----\n";

static const char CLIENT_CRT[] =
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBLzCB1wIUdUB+lVYMzv9aImIC8blgtl9VikIwCgYIKoZIzj0EAwIwGDEWMBQG\n"
    "A1UEAwwNTHlyaWMgVGVzdCBDQTAgFw0yNjA3MTgxOTQ2MjRaGA8yMTI2MDYyNDE5\n"
    "NDYyNFowHDEaMBgGA1UEAwwRbHlyaWMtdGVzdC1jbGllbnQwWTATBgcqhkjOPQIB\n"
    "BggqhkjOPQMBBwNCAASd3zE8mkFLmJSIAY+7DtrPC8P5YmxEuDLkF+iQ4V4UcZqo\n"
    "w5QFHvSNU3H/l+GiwUZPDj6Vtb1QfjW57CDrb5obMAoGCCqGSM49BAMCA0cAMEQC\n"
    "IDvZWNuawAlkcFTzQwiJNrH2esyGsS0xXx0g8G1Pa16ZAiAtez4cY3edXYBK2NUE\n"
    "XFRFxntxwDw+tH0nSu02YuyDxg==\n"
    "-----END CERTIFICATE-----\n";

static const char CLIENT_KEY[] =
    "-----BEGIN PRIVATE KEY-----\n"
    "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgDk7Fx3GHeDogly+Q\n"
    "CLrpmCJmHmEvlxxMCwToLV6JSKehRANCAASd3zE8mkFLmJSIAY+7DtrPC8P5YmxE\n"
    "uDLkF+iQ4V4UcZqow5QFHvSNU3H/l+GiwUZPDj6Vtb1QfjW57CDrb5ob\n"
    "-----END PRIVATE KEY-----\n";

/* ── 3-level PKI for chain-building coverage (#6125) ──────────────────────
 * root -> intermediate -> leaf, generated offline with `openssl` (see the
 * PR). `CHAIN_LEAF_PLUS_INTER_CRT` and `CHAIN_ROOT2_PLUS_ROOT_CRT` are
 * concatenated PEM blocks (adjacent C string literals), matching the
 * multi-certificate bundle shape a real deployment presents. */

static const char CHAIN_ROOT_CRT[] =
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBfjCCASSgAwIBAgIBATAKBggqhkjOPQQDAjAdMRswGQYDVQQDDBJMeXJpYyBU\n"
    "ZXN0IFJvb3QgQ0EwIBcNMjYwODIzMDMyNDUzWhgPMjEyNjA3MzAwMzI0NTNaMB0x\n"
    "GzAZBgNVBAMMEkx5cmljIFRlc3QgUm9vdCBDQTBZMBMGByqGSM49AgEGCCqGSM49\n"
    "AwEHA0IABE4eHBIsFSs3QMar6ngrpTMsxrZGvZEhfM9gnrgFg9iZxzNDZJmCwKwe\n"
    "c7WhPH88H836pkyGkWg2RpDNV2vdetmjUzBRMB0GA1UdDgQWBBSPE59MoEGS7K3C\n"
    "+gQYtqnfAAIlrTAfBgNVHSMEGDAWgBSPE59MoEGS7K3C+gQYtqnfAAIlrTAPBgNV\n"
    "HRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIEe0TTQXeCxh/mFd5WbhXs2e\n"
    "n+aate/R8jguhu+2z4oEAiEAo4bc6pOLDVDqawC4YvHkQ0iROE9Fl51sYcil423p\n"
    "mts=\n"
    "-----END CERTIFICATE-----\n";

static const char CHAIN_LEAF_PLUS_INTER_CRT[] =
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBwTCCAWagAwIBAgIUZ4WRtav17qGlHwQdkpTihqRRrNAwCgYIKoZIzj0EAwIw\n"
    "JTEjMCEGA1UEAwwaTHlyaWMgVGVzdCBJbnRlcm1lZGlhdGUgQ0EwIBcNMjYwODIz\n"
    "MDMyNDUzWhgPMjEyNjA3MzAwMzI0NTNaMBsxGTAXBgNVBAMMEGx5cmljLWNoYWlu\n"
    "LWxlYWYwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATOg0BLB3ZhRaG4qWc6y7zZ\n"
    "KFPTsiC16UsjjSD7rEk0AfHqN8J7qJmj9cCjD1ctmpbWyk07H0/wEKGqdxdB7WGT\n"
    "o3wwejAMBgNVHRMBAf8EAjAAMA4GA1UdDwEB/wQEAwIHgDAaBgNVHREEEzARggls\n"
    "b2NhbGhvc3SHBH8AAAEwHQYDVR0OBBYEFJ714E3LTstI6/RTRfwlyduimr/PMB8G\n"
    "A1UdIwQYMBaAFONsXNCnuaFCJNPjH1ABbQEb0PjEMAoGCCqGSM49BAMCA0kAMEYC\n"
    "IQDOS8YdfIdjqf1digwHPW5S1sB7LyG9FHKlYDIUONDgvwIhAJaWIHC5zmX4hoKD\n"
    "+SMEwlOayNYQPXY+N8b8X5PPDDVn\n"
    "-----END CERTIFICATE-----\n"
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBrTCCAVKgAwIBAgIULpQQwbqNoX2BWmu0sXAEy2aLS1IwCgYIKoZIzj0EAwIw\n"
    "HTEbMBkGA1UEAwwSTHlyaWMgVGVzdCBSb290IENBMCAXDTI2MDgyMzAzMjQ1M1oY\n"
    "DzIxMjYwNzMwMDMyNDUzWjAlMSMwIQYDVQQDDBpMeXJpYyBUZXN0IEludGVybWVk\n"
    "aWF0ZSBDQTBZMBMGByqGSM49AgEGCCqGSM49AwEHA0IABKRApG9ffe7I2UTlXKMK\n"
    "K481UliUlpYw4xj30pypYIDokCp3G7saI3uSTCOV081Y06fNj4y0ziKnDYywRTdP\n"
    "skqjZjBkMBIGA1UdEwEB/wQIMAYBAf8CAQAwDgYDVR0PAQH/BAQDAgEGMB0GA1Ud\n"
    "DgQWBBTjbFzQp7mhQiTT4x9QAW0BG9D4xDAfBgNVHSMEGDAWgBSPE59MoEGS7K3C\n"
    "+gQYtqnfAAIlrTAKBggqhkjOPQQDAgNJADBGAiEAq3hgEzrZwtNcVC28OkZ8fGZh\n"
    "czOuJRjflNpPcA6jy3kCIQCQZF2KK+PiorlwM/gs88NY2H4+pOHJdZwn+mvB8dPu\n"
    "GQ==\n"
    "-----END CERTIFICATE-----\n";

static const char CHAIN_LEAF_KEY[] =
    "-----BEGIN PRIVATE KEY-----\n"
    "MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgVrRtWkwa0D5KJbzq\n"
    "Uj/OtMRGd31IbRZHy0dtCyu3bnChRANCAATOg0BLB3ZhRaG4qWc6y7zZKFPTsiC1\n"
    "6UsjjSD7rEk0AfHqN8J7qJmj9cCjD1ctmpbWyk07H0/wEKGqdxdB7WGT\n"
    "-----END PRIVATE KEY-----\n";

/* A second, unrelated root — used first in a two-anchor CA bundle so the
 * test proves the SECOND anchor (the real root, which actually signs the
 * presented chain) is still trusted, not just the first. */
static const char CHAIN_ROOT2_PLUS_ROOT_CRT[] =
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBoDCCAUagAwIBAgIBATAKBggqhkjOPQQDAjAuMSwwKgYDVQQDDCNMeXJpYyBU\n"
    "ZXN0IFJvb3QyIENBICh1bnVzZWQgYW5jaG9yKTAgFw0yNjA4MjMwMzI0NTlaGA8y\n"
    "MTI2MDczMDAzMjQ1OVowLjEsMCoGA1UEAwwjTHlyaWMgVGVzdCBSb290MiBDQSAo\n"
    "dW51c2VkIGFuY2hvcikwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAARJg4EMqOZf\n"
    "6QBwF4fYclLZxTmyOQbJDkGUKt71WXP/FBFjM2h54Odh4tGHtARz4QK2NcqIuqiM\n"
    "ucMCsMxga2Wdo1MwUTAdBgNVHQ4EFgQUVGpcrquF4YDvBTNa2sksFDKQgNkwHwYD\n"
    "VR0jBBgwFoAUVGpcrquF4YDvBTNa2sksFDKQgNkwDwYDVR0TAQH/BAUwAwEB/zAK\n"
    "BggqhkjOPQQDAgNIADBFAiBq/TkNo9l2mjgZmj7XQceU0vRxPOIoWR2y0cr11fZL\n"
    "SgIhAKw9Q1VemSc2rA/TUusUKOT4YzSLYk5ucwWmojWFkMnU\n"
    "-----END CERTIFICATE-----\n"
    "-----BEGIN CERTIFICATE-----\n"
    "MIIBfjCCASSgAwIBAgIBATAKBggqhkjOPQQDAjAdMRswGQYDVQQDDBJMeXJpYyBU\n"
    "ZXN0IFJvb3QgQ0EwIBcNMjYwODIzMDMyNDUzWhgPMjEyNjA3MzAwMzI0NTNaMB0x\n"
    "GzAZBgNVBAMMEkx5cmljIFRlc3QgUm9vdCBDQTBZMBMGByqGSM49AgEGCCqGSM49\n"
    "AwEHA0IABE4eHBIsFSs3QMar6ngrpTMsxrZGvZEhfM9gnrgFg9iZxzNDZJmCwKwe\n"
    "c7WhPH88H836pkyGkWg2RpDNV2vdetmjUzBRMB0GA1UdDgQWBBSPE59MoEGS7K3C\n"
    "+gQYtqnfAAIlrTAfBgNVHSMEGDAWgBSPE59MoEGS7K3C+gQYtqnfAAIlrTAPBgNV\n"
    "HRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0gAMEUCIEe0TTQXeCxh/mFd5WbhXs2e\n"
    "n+aate/R8jguhu+2z4oEAiEAo4bc6pOLDVDqawC4YvHkQ0iROE9Fl51sYcil423p\n"
    "mts=\n"
    "-----END CERTIFICATE-----\n";

static const char REQUEST[] = "PING from lyric client";
static const char RESPONSE[] = "PONG from lyric server";

/* Bound the loopback I/O so a mishandshake can never hang the test. */
static void set_timeout(int fd) {
    lyric_sock_set_timeouts(fd, 5000);
}

/* ── Plain (non-TLS) socket round-trip ────────────────────────────────── */

static void* plain_server(void* arg) {
    int listen_fd = *(int*)arg;
    int fd = lyric_sock_accept(listen_fd);
    if (fd < 0) return NULL;
    set_timeout(fd);
    uint8_t buf[128];
    int64_t n = lyric_sock_read(fd, buf, sizeof(buf));
    if (n > 0) lyric_sock_write(fd, buf, n); /* echo */
    lyric_sock_close(fd);
    return NULL;
}

static void test_plain_roundtrip(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    CHECK(port > 0);

    int64_t th = 0;
    lyric_thread_create(&th, plain_server, &listen_fd);

    int fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(fd >= 0);
    set_timeout(fd);
    CHECK(lyric_sock_write(fd, (const uint8_t*)REQUEST, (int64_t)strlen(REQUEST)) ==
          (int64_t)strlen(REQUEST));
    uint8_t buf[128];
    int64_t n = lyric_sock_read(fd, buf, sizeof(buf));
    CHECK(n == (int64_t)strlen(REQUEST));
    CHECK(memcmp(buf, REQUEST, (size_t)n) == 0);
    lyric_sock_close(fd);

    lyric_thread_join(th, NULL);
    lyric_sock_close(listen_fd);
}

/* lyric_sock_peer_string reports the connected peer as "ip:port", and "" for
 * a descriptor it cannot resolve. */
static void test_sock_peer_string(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    int client = lyric_sock_connect("127.0.0.1", port);
    CHECK(client >= 0);
    int server = lyric_sock_accept(listen_fd);
    CHECK(server >= 0);

    LyricString* peer = lyric_sock_peer_string(server);
    char want_prefix[] = "127.0.0.1:";
    CHECK(lyric_string_len(peer) > (int64_t)strlen(want_prefix));
    CHECK(memcmp(LYRIC_STRING_DATA(peer), want_prefix, strlen(want_prefix)) == 0);
    lyric_release(peer);

    LyricString* none = lyric_sock_peer_string(-1);
    CHECK(lyric_string_len(none) == 0);
    lyric_release(none);

    lyric_sock_close(server);
    lyric_sock_close(client);
    lyric_sock_close(listen_fd);
}

/* ── Portable accept() interrupt (issue #6806) ────────────────────────── */

/* lyric_sock_accept_interruptible must still accept a real connection
 * normally when nobody signals the wake pipe -- the interrupt path is an
 * ADDITION to ordinary accept(), not a replacement of it. */
static void test_accept_interruptible_normal(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    CHECK(port > 0);

    int wake_read = -1, wake_write = -1;
    CHECK(lyric_sock_wake_pipe_new(&wake_read, &wake_write) == 0);
    CHECK(wake_read >= 0 && wake_write >= 0);

    int64_t th = 0;
    lyric_thread_create(&th, plain_server, &listen_fd); /* uses lyric_sock_accept, not this fn -- just needs a peer */

    int cfd = lyric_sock_connect("127.0.0.1", port);
    CHECK(cfd >= 0);
    lyric_sock_close(cfd);
    lyric_thread_join(th, NULL);

    /* Now exercise the interruptible variant directly against a second,
     * fresh connection so this test proves ITS accept path, not just
     * plain_server's. */
    int listen_fd2 = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd2 >= 0);
    int port2 = lyric_sock_local_port(listen_fd2);
    CHECK(port2 > 0);

    int cfd2 = lyric_sock_connect("127.0.0.1", port2);
    CHECK(cfd2 >= 0);
    /* The connect() above lands in the listen backlog before accept runs
     * (same reasoning test_plain_roundtrip's own single-thread server
     * relies on for a same-thread accept), so this blocks only briefly. */
    int accepted = lyric_sock_accept_interruptible(listen_fd2, wake_read);
    CHECK(accepted >= 0);
    lyric_sock_close(accepted);
    lyric_sock_close(cfd2);
    lyric_sock_close(listen_fd2);

    lyric_sock_close(wake_read);
    lyric_sock_close(wake_write);
    lyric_sock_close(listen_fd);
}

typedef struct {
    int listen_fd;
    int wake_read_fd;
    volatile int result; /* set once the blocked call returns */
    volatile int done;
} interrupt_arg;

static void* blocked_acceptor(void* p) {
    interrupt_arg* a = (interrupt_arg*)p;
    a->result = lyric_sock_accept_interruptible(a->listen_fd, a->wake_read_fd);
    /* Release-store ordering isn't the point here (this is a test, not the
     * production kernel) -- a plain store is enough for pthread_join's own
     * synchronizes-with edge to make it visible to the joining thread. */
    a->done = 1;
    return NULL;
}

/* The headline regression case: a listener with NO pending connection at
 * all (the accept thread must be genuinely parked inside poll()), signaled
 * purely via the wake pipe -- no socket-level shutdown()/close() involved.
 * This is the exact call shape `Std.TcpHost.hostStopListener` will use on
 * every target (Linux included, not just the previously-unverified macOS
 * path) once the Lyric kernel switches to this seam. */
static void test_accept_interruptible_wakeup(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);

    int wake_read = -1, wake_write = -1;
    CHECK(lyric_sock_wake_pipe_new(&wake_read, &wake_write) == 0);
    CHECK(wake_read >= 0 && wake_write >= 0);

    interrupt_arg arg;
    arg.listen_fd = listen_fd;
    arg.wake_read_fd = wake_read;
    arg.result = -999;
    arg.done = 0;

    int64_t th = 0;
    lyric_thread_create(&th, blocked_acceptor, &arg);

    /* No deterministic way to observe "the other thread is now parked in
     * poll()" from here; a short, generous sleep gives it every chance to
     * get there before we signal -- if it hasn't, the signal still arrives
     * in the pipe and poll() sees it as soon as the thread does call it, so
     * this is a timing nicety, not a correctness requirement (unlike
     * plain_server's connect-lands-in-backlog trick above, which IS load
     * bearing). */
    lyric_sleep_nanos(20 * 1000 * 1000); /* 20ms */

    CHECK(lyric_sock_wake_pipe_signal(wake_write) == 0);
    lyric_thread_join(th, NULL);

    CHECK(arg.done == 1);
    CHECK(arg.result == -2); /* the interrupt sentinel, not an error and not a real fd */

    lyric_sock_close(wake_read);
    lyric_sock_close(wake_write);
    lyric_sock_close(listen_fd);
}

/* A signal sent BEFORE the accept call ever runs must still wake it (no
 * lost-wakeup race): the pipe buffer holds the byte until read, exactly
 * like a POSIX semaphore's count, so ordering the signal first is just as
 * valid as signaling a thread already parked in poll(). */
static void test_accept_interruptible_presignaled(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);

    int wake_read = -1, wake_write = -1;
    CHECK(lyric_sock_wake_pipe_new(&wake_read, &wake_write) == 0);
    CHECK(wake_read >= 0 && wake_write >= 0);

    CHECK(lyric_sock_wake_pipe_signal(wake_write) == 0);

    int result = lyric_sock_accept_interruptible(listen_fd, wake_read);
    CHECK(result == -2);

    lyric_sock_close(wake_read);
    lyric_sock_close(wake_write);
    lyric_sock_close(listen_fd);
}

/* Signaling twice before the pipe is ever drained must not be treated as a
 * failure (a full/duplicate write on a small pipe buffer hits EAGAIN on the
 * non-blocking write end, which lyric_sock_wake_pipe_signal must swallow). */
static void test_accept_interruptible_double_signal(void) {
    int wake_read = -1, wake_write = -1;
    CHECK(lyric_sock_wake_pipe_new(&wake_read, &wake_write) == 0);
    CHECK(lyric_sock_wake_pipe_signal(wake_write) == 0);
    CHECK(lyric_sock_wake_pipe_signal(wake_write) == 0);
    lyric_sock_close(wake_read);
    lyric_sock_close(wake_write);
}

/* ── TLS scenario harness ─────────────────────────────────────────────── */

typedef struct {
    int listen_fd;
    void* server_ctx;
    int accept_ok;       /* server handshake succeeded */
    int echoed;          /* server read + wrote the request back */
    char alpn[32];       /* server-side negotiated ALPN */
} tls_server_arg;

static void* tls_server(void* p) {
    tls_server_arg* a = (tls_server_arg*)p;
    int fd = lyric_sock_accept(a->listen_fd);
    if (fd < 0) return NULL;
    set_timeout(fd);
    void* conn = lyric_tls_server_accept(a->server_ctx, fd);
    if (!conn) {
        a->accept_ok = 0;
        lyric_sock_close(fd);
        return NULL;
    }
    a->accept_ok = 1;
    lyric_tls_alpn(conn, a->alpn, sizeof(a->alpn));
    uint8_t buf[256];
    int64_t n = lyric_tls_read(conn, buf, sizeof(buf));
    if (n > 0) {
        lyric_tls_write(conn, (const uint8_t*)RESPONSE, (int64_t)strlen(RESPONSE));
        a->echoed = 1;
    }
    lyric_tls_shutdown(conn);
    lyric_tls_free(conn);
    lyric_sock_close(fd);
    return NULL;
}

/* Drive one full client<->server TLS scenario.  Returns 1 iff the client
 * handshake succeeded; writes the client-side negotiated ALPN into
 * `client_alpn` and the round-trip success into `*rt_ok`. */
/* Set by a test to free the client context as soon as it has connected, as
 * Std.TcpHost does: the connection must keep working without it. */
static int g_free_client_ctx_after_connect = 0;

static int run_tls_scenario(void* server_ctx, void* client_ctx, const char* sni,
                            const char* client_alpn_csv, char* client_alpn, int* rt_ok,
                            tls_server_arg* srv_out) {
    *rt_ok = 0;
    if (client_alpn) client_alpn[0] = '\0';

    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    CHECK(port > 0);

    tls_server_arg sa;
    memset(&sa, 0, sizeof(sa));
    sa.listen_fd = listen_fd;
    sa.server_ctx = server_ctx;

    int64_t th = 0;
    lyric_thread_create(&th, tls_server, &sa);

    int fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(fd >= 0);
    set_timeout(fd);
    void* conn = lyric_tls_client_connect(client_ctx, fd, sni, client_alpn_csv);
    if (g_free_client_ctx_after_connect) lyric_tls_ctx_free(client_ctx);
    int client_ok = conn != NULL;
    if (conn) {
        if (client_alpn) lyric_tls_alpn(conn, client_alpn, 32);
        if (lyric_tls_write(conn, (const uint8_t*)REQUEST, (int64_t)strlen(REQUEST)) > 0) {
            uint8_t buf[256];
            int64_t n = lyric_tls_read(conn, buf, sizeof(buf));
            if (n == (int64_t)strlen(RESPONSE) && memcmp(buf, RESPONSE, (size_t)n) == 0) {
                *rt_ok = 1;
            }
        }
        lyric_tls_shutdown(conn);
        lyric_tls_free(conn);
    }
    lyric_sock_close(fd);
    lyric_thread_join(th, NULL);
    lyric_sock_close(listen_fd);
    if (srv_out) *srv_out = sa;
    return client_ok;
}

static void test_client_ctx_freed_after_connect(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        g_free_client_ctx_after_connect = 1;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        g_free_client_ctx_after_connect = 0;
        CHECK(ok == 1);
        CHECK(rt == 1); /* reads and writes after the context is gone */
        CHECK(srv.echoed == 1);
    } else {
        lyric_tls_ctx_free(client);
    }
    lyric_tls_ctx_free(server);
}

static void test_tls_server_auth(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "h2,http/1.1", calpn, &rt, &srv);
        CHECK(ok == 1);
        CHECK(rt == 1);
        CHECK(srv.accept_ok == 1);
        CHECK(srv.echoed == 1);
        CHECK(strcmp(calpn, "http/1.1") == 0);       /* client-side negotiated */
        CHECK(strcmp(srv.alpn, "http/1.1") == 0);    /* server-side negotiated */
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* #6125: server presents a leaf + intermediate chain (`use_identity`); the
 * client trusts ONLY the root, not the intermediate.  Before the fix,
 * `use_identity` sent only the leaf (the intermediate was silently
 * dropped), so a client that hadn't cached the intermediate separately
 * failed chain validation.  With the fix, `SSL_CTX_add1_chain_cert`
 * installs the intermediate too, and the handshake succeeds. */
static void test_tls_server_chain(void) {
    void* server = lyric_tls_server_new(CHAIN_LEAF_PLUS_INTER_CRT, CHAIN_LEAF_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CHAIN_ROOT_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        CHECK(ok == 1);
        CHECK(rt == 1);
        CHECK(srv.accept_ok == 1);
        CHECK(srv.echoed == 1);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* #6125: client's CA bundle carries TWO anchors — an unrelated root2 first,
 * then the real root second.  The server's chain is rooted at the real
 * root, not root2.  Before the fix, `add_ca` registered only the first
 * anchor (root2), so the second (real) anchor was silently dropped and
 * validation failed even though a valid anchor was present in the bundle.
 * With the fix, both anchors are registered and the handshake succeeds. */
static void test_multi_anchor_ca_bundle(void) {
    void* server = lyric_tls_server_new(CHAIN_LEAF_PLUS_INTER_CRT, CHAIN_LEAF_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CHAIN_ROOT2_PLUS_ROOT_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        CHECK(ok == 1);
        CHECK(rt == 1);
        CHECK(srv.accept_ok == 1);
        CHECK(srv.echoed == 1);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* N9.4 (#6105): the ADDITIVE client constructor (docs/61 §3.2
 * `withCaCertificate`) — same handshake as test_tls_server_auth, but built
 * via lyric_tls_client_new_additive instead of lyric_tls_client_new.
 * Proves the wiring path (add_ca still runs on top of the unconditionally-
 * loaded system default paths) without needing a fake trust anchor
 * planted in the host's real system store — the server's chain validates
 * against CA_CRT exactly as it would in exclusive mode. */
static void test_tls_client_additive_ca(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new_additive(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        CHECK(ok == 1);
        CHECK(rt == 1);
        CHECK(srv.accept_ok == 1);
        CHECK(srv.echoed == 1);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* Additive constructor rejects an empty ca_pem outright (nothing to add) —
 * unlike lyric_tls_client_new, which treats "" as "use system trust only". */
static void test_tls_client_additive_requires_ca(void) {
    void* client = lyric_tls_client_new_additive("", 12, 0);
    CHECK(client == NULL);
}

static void test_tls_tls13_floor(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 13, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 13, 0); /* client also pins 1.3 */
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, NULL);
        CHECK(ok == 1);
        CHECK(rt == 1);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

static void test_mtls_accept(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, CA_CRT, 1, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        CHECK(lyric_tls_client_set_identity(client, CLIENT_CRT, CLIENT_KEY) == 0);
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        CHECK(ok == 1);
        CHECK(rt == 1);
        CHECK(srv.accept_ok == 1);
        /* The identity is fixed once a connection has been made. */
        CHECK(lyric_tls_client_set_identity(client, CLIENT_CRT, CLIENT_KEY) == -1);
        char err[256];
        CHECK(lyric_tls_last_error(err, (int32_t)sizeof err) > 0);
        CHECK(strstr(err, "first connection") != NULL);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* A client CA without require_client_cert: a client may present no
 * certificate and still connect. */
static void test_mtls_optional_no_client_cert(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, CA_CRT, 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        CHECK(ok == 1);
        CHECK(rt == 1);
        CHECK(srv.accept_ok == 1);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

static void test_mtls_reject_no_client_cert(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, CA_CRT, 1, "http/1.1");
    CHECK(server != NULL);
    /* Client presents NO certificate — the server requires one. */
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        (void)ok; /* TLS 1.3: the client's handshake returns before the server
                   * validates the client cert (client auth is the last flight),
                   * so `ok` may be 1 with the rejection surfacing on the next
                   * read.  The guarantees that hold on every version are that the
                   * server refuses the peer and no data round-trips. */
        CHECK(rt == 0);
        CHECK(srv.accept_ok == 0); /* server refused the certificate-less peer */
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

static void test_hostname_mismatch_rejected(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        /* Chains to the CA, but the cert is for localhost, not example.com. */
        int ok = run_tls_scenario(server, client, "example.com", "http/1.1", calpn, &rt, NULL);
        CHECK(ok == 0);
        CHECK(rt == 0);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

static void test_insecure_skip_verify(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    /* No CA, insecure=1: a hostname the cert does not cover still connects. */
    void* client = lyric_tls_client_new("", 12, 1);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        int ok = run_tls_scenario(server, client, "not-in-cert.example", "http/1.1", calpn, &rt, NULL);
        CHECK(ok == 1);
        CHECK(rt == 1);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* #6109: a non-insecure client connect with an empty host has no name to
 * verify against and MUST be refused (fail closed) rather than silently
 * downgraded to chain-only validation.  The insecure path (tested above)
 * is the only one allowed to skip hostname verification. */
static void test_empty_host_refused(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0); /* not insecure */
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        int ok = run_tls_scenario(server, client, "", "http/1.1", calpn, &rt, NULL);
        CHECK(ok == 0); /* refused: hostname verification on, no host to verify */
        CHECK(rt == 0);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

#if !defined(_WIN32)
/* #6114 (CVE-2024-5535): an empty client ALPN protocol list (inlen == 0)
 * must NOT be forwarded into SSL_select_next_proto — on unpatched OpenSSL
 * (incl. the 3.0.13 this suite runs against) that is an out-of-bounds read.
 * The seam's alpn_pick guards it and returns "no protocol"; asserted here
 * directly (and run under ASan, which would flag the overread if the guard
 * regressed).  Version-independent: the guard returns before any OpenSSL
 * call, so this holds on patched libraries too. */
static void test_alpn_empty_client_list_guard(void) {
    /* Valid, non-empty server list ("http/1.1", length-prefixed). */
    static const unsigned char server_wire[] = {8, 'h', 't', 't', 'p', '/', '1', '.', '1'};
    const unsigned char* out = NULL;
    unsigned char outlen = 0;

    /* Empty client list: NULL/0 — must be refused without reading `in`. */
    CHECK(lyric_tls_alpn_pick(server_wire, sizeof(server_wire), NULL, 0, &out, &outlen) == 0);
    /* A non-NULL-but-zero-length client list is equally guarded. */
    static const unsigned char dummy = 0;
    CHECK(lyric_tls_alpn_pick(server_wire, sizeof(server_wire), &dummy, 0, &out, &outlen) == 0);

    if (lyric_tls_available()) {
        /* Positive control: a valid overlapping client list negotiates. */
        static const unsigned char client_wire[] = {8, 'h', 't', 't', 'p', '/', '1', '.', '1'};
        out = NULL;
        outlen = 0;
        CHECK(lyric_tls_alpn_pick(server_wire, sizeof(server_wire),
                                  client_wire, sizeof(client_wire), &out, &outlen) == 1);
        CHECK(outlen == 8 && out != NULL && memcmp(out, "http/1.1", 8) == 0);
        /* Non-overlapping client list negotiates nothing. */
        static const unsigned char other_wire[] = {6, 's', 'p', 'd', 'y', '/', '3'};
        CHECK(lyric_tls_alpn_pick(server_wire, sizeof(server_wire),
                                  other_wire, sizeof(other_wire), &out, &outlen) == 0);
    }
}
#endif

/* End-to-end no-ALPN-overlap: a client offering only a protocol the server
 * does not advertise completes the handshake with NO protocol negotiated —
 * exercises server_alpn_select's inlen>0 no-overlap path (NOACK), not a crash.
 * Schannel refuses the handshake instead, as RFC 7301 requires. */
static void test_alpn_no_overlap_handshake(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "spdy/3", calpn, &rt, &srv);
#if defined(_WIN32)
        /* Schannel follows RFC 7301 §3.2: a server that shares no protocol
         * with the client's offer ends the handshake with a
         * no_application_protocol alert (D209). */
        (void)ok;
        CHECK(rt == 0);
        CHECK(srv.accept_ok == 0);
#else
        CHECK(ok == 1); /* handshake completes despite no ALPN overlap */
        CHECK(rt == 1);
        CHECK(strcmp(calpn, "") == 0);    /* no protocol negotiated client-side */
        CHECK(strcmp(srv.alpn, "") == 0); /* nor server-side */
#endif
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* #6117: lock in the documented seam behavior of require_client_cert with no
 * client_ca_pem.  Enforcing the "must pin a client CA" rule is the Lyric layer's
 * job (Std.TcpHost.validateServerConfig, #6042); the seam verifies only against
 * the anchors it is given, so with NO CA it enables no client-cert check and a
 * certificate-less client connects normally.  This test guards against a silent
 * change to that contract (e.g. accidentally enabling verify against an empty
 * store, which would reject every client). */
static void test_server_require_client_cert_without_ca(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 1, "http/1.1");
    CHECK(server != NULL);
    void* client = lyric_tls_client_new(CA_CRT, 12, 0); /* presents no client cert */
    CHECK(client != NULL);
    if (server && client) {
        char calpn[32];
        int rt = 0;
        tls_server_arg srv;
        int ok = run_tls_scenario(server, client, "localhost", "http/1.1", calpn, &rt, &srv);
        CHECK(ok == 1); /* no CA pinned => no client-cert enforcement at the seam */
        CHECK(rt == 1);
        CHECK(srv.accept_ok == 1);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

/* ── Standalone PEM validation (issue #6103 item B) ───────────────────── */

static void test_validate_cert_pem(void) {
    CHECK(lyric_tls_validate_cert_pem(SERVER_CRT) == 1);
    CHECK(lyric_tls_validate_cert_pem("not a certificate") == 0);
    char err[256];
    lyric_tls_last_error(err, sizeof(err));
    CHECK(strlen(err) > 0);
}

static void test_validate_key_pem(void) {
    CHECK(lyric_tls_validate_key_pem(SERVER_KEY) == 1);
    CHECK(lyric_tls_validate_key_pem("not a key") == 0);
}

static void test_validate_identity_pem(void) {
    CHECK(lyric_tls_validate_identity_pem(SERVER_CRT, SERVER_KEY) == 1);
    CHECK(lyric_tls_validate_identity_pem(CLIENT_CRT, CLIENT_KEY) == 1);
    /* Same-algorithm (both EC) wrong-key pairing: SERVER_CRT's public key
     * does not match CLIENT_KEY. SSL_CTX_check_private_key catches this
     * (unlike the dotnet twin's CreateFromPemFile, which conflates it with
     * "malformed" -- see tls_host.l's module header for that asymmetry). */
    CHECK(lyric_tls_validate_identity_pem(SERVER_CRT, CLIENT_KEY) == 0);
}

/* ── LyricString-returning conveniences (issue #6103 item C) ──────────── */

static void test_last_error_string(void) {
    CHECK(lyric_tls_validate_cert_pem("garbage") == 0);
    LyricString* msg = lyric_tls_last_error_string();
    CHECK(msg != NULL);
    CHECK(lyric_string_len(msg) > 0);
    lyric_release(msg);
}

/* run_tls_scenario reads back ALPN via the raw lyric_tls_alpn buffer API
 * on the CLIENT side (client_alpn out-param); exercise the LyricString
 * wrapper directly against the SERVER side's negotiated connection so
 * both call shapes are covered without duplicating the handshake.
 *
 * Both sides exchange a request/response before tearing down so the
 * negotiated-connection checks run against a live peer. */
static int alpn_string_server_saw_conn;

static void* alpn_string_server(void* arg) {
    int listen_fd = *(int*)arg;
    int fd = lyric_sock_accept(listen_fd);
    if (fd < 0) return NULL;
    set_timeout(fd);
    void* server_ctx = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "h2,http/1.1");
    void* conn = lyric_tls_server_accept(server_ctx, fd);
    if (conn) {
        alpn_string_server_saw_conn = 1;
        LyricString* s = lyric_tls_alpn_string(conn);
        CHECK(s != NULL);
        CHECK(lyric_string_len(s) == 2);
        CHECK(memcmp(LYRIC_STRING_DATA(s), "h2", 2) == 0);
        lyric_release(s);
        uint8_t buf[256];
        int64_t n = lyric_tls_read(conn, buf, sizeof(buf));
        if (n > 0) lyric_tls_write(conn, (const uint8_t*)RESPONSE, (int64_t)strlen(RESPONSE));
        lyric_tls_shutdown(conn);
        lyric_tls_free(conn);
    }
    lyric_tls_ctx_free(server_ctx);
    lyric_sock_close(fd);
    return NULL;
}

static void test_alpn_string(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    CHECK(port > 0);

    alpn_string_server_saw_conn = 0;
    int64_t th = 0;
    lyric_thread_create(&th, alpn_string_server, &listen_fd);

    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    int fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(fd >= 0);
    set_timeout(fd);
    void* conn = lyric_tls_client_connect(client, fd, "localhost", "h2,http/1.1");
    CHECK(conn != NULL);
    if (conn) {
        if (lyric_tls_write(conn, (const uint8_t*)REQUEST, (int64_t)strlen(REQUEST)) > 0) {
            uint8_t buf[256];
            lyric_tls_read(conn, buf, sizeof(buf));
        }
        lyric_tls_shutdown(conn);
        lyric_tls_free(conn);
    }
    lyric_sock_close(fd);
    lyric_thread_join(th, NULL);
    CHECK(alpn_string_server_saw_conn == 1); /* server side actually negotiated a conn */
    lyric_sock_close(listen_fd);
    lyric_tls_ctx_free(client);
}

/* A NULL connection (mirrors lyric_tls_alpn's own `!conn` guard) returns
 * the empty LyricString, never NULL/crash. */
static void test_alpn_string_null_conn(void) {
    LyricString* s = lyric_tls_alpn_string(NULL);
    CHECK(s != NULL);
    CHECK(lyric_string_len(s) == 0);
    lyric_release(s);
}

/* ── LyricList[Byte] bridging (issue #6103 item C) ────────────────────── */

static LyricList* list_of_bytes(const char* s) {
    LyricList* l = lyric_list_new(0);
    for (const char* p = s; *p; p++) {
        lyric_list_push(l, (int64_t)(unsigned char)*p);
    }
    return l;
}

static int list_equals_str(LyricList* l, const char* s) {
    int64_t n = (int64_t)strlen(s);
    if (lyric_list_len(l) != n) return 0;
    for (int64_t i = 0; i < n; i++) {
        if (lyric_list_get(l, i) != (int64_t)(unsigned char)s[i]) return 0;
    }
    return 1;
}

static void test_sock_bytes_roundtrip(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    CHECK(port > 0);

    int64_t th = 0;
    lyric_thread_create(&th, plain_server, &listen_fd);

    int fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(fd >= 0);
    set_timeout(fd);

    LyricList* out = list_of_bytes(REQUEST);
    CHECK(lyric_sock_write_bytes(fd, out) == (int64_t)strlen(REQUEST));
    int32_t ok = 0;
    LyricList* in = lyric_sock_read_bytes(fd, 128, &ok);
    CHECK(ok == 1);
    CHECK(list_equals_str(in, REQUEST)); /* plain_server echoes verbatim */
    lyric_release(out);
    lyric_release(in);
    lyric_sock_close(fd);

    lyric_thread_join(th, NULL);
    lyric_sock_close(listen_fd);
}

static void test_sock_write_bytes_edge_cases(void) {
    CHECK(lyric_sock_write_bytes(-1, NULL) == 0); /* empty/NULL list is a no-op write */
    LyricList* empty = lyric_list_new(0);
    CHECK(lyric_sock_write_bytes(-1, empty) == 0);
    lyric_release(empty);
}

static void* tls_bytes_server_conn;

static void* tls_bytes_server(void* arg) {
    int listen_fd = *(int*)arg;
    int fd = lyric_sock_accept(listen_fd);
    if (fd < 0) return NULL;
    set_timeout(fd);
    void* server_ctx = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "");
    void* conn = lyric_tls_server_accept(server_ctx, fd);
    if (conn) {
        tls_bytes_server_conn = conn;
        int32_t ok = 0;
        LyricList* in = lyric_tls_read_bytes(conn, 256, &ok);
        if (ok == 1 && list_equals_str(in, REQUEST)) {
            LyricList* out = list_of_bytes(RESPONSE);
            lyric_tls_write_bytes(conn, out);
            lyric_release(out);
        }
        lyric_release(in);
        lyric_tls_shutdown(conn);
        lyric_tls_free(conn);
    }
    lyric_tls_ctx_free(server_ctx);
    lyric_sock_close(fd);
    return NULL;
}

static void test_tls_bytes_roundtrip(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    CHECK(port > 0);

    tls_bytes_server_conn = NULL;
    int64_t th = 0;
    lyric_thread_create(&th, tls_bytes_server, &listen_fd);

    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    int fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(fd >= 0);
    set_timeout(fd);
    void* conn = lyric_tls_client_connect(client, fd, "localhost", "");
    CHECK(conn != NULL);
    if (conn) {
        LyricList* out = list_of_bytes(REQUEST);
        CHECK(lyric_tls_write_bytes(conn, out) == (int64_t)strlen(REQUEST));
        lyric_release(out);
        int32_t ok = 0;
        LyricList* in = lyric_tls_read_bytes(conn, 256, &ok);
        CHECK(ok == 1);
        CHECK(list_equals_str(in, RESPONSE));
        lyric_release(in);
        lyric_tls_shutdown(conn);
        lyric_tls_free(conn);
    }
    lyric_sock_close(fd);
    lyric_thread_join(th, NULL);
    CHECK(tls_bytes_server_conn != NULL);
    lyric_sock_close(listen_fd);
    lyric_tls_ctx_free(client);
}

/* ── Socket timeouts (#7268) ──────────────────────────────────────────── */

static int64_t mono_ms(void) {
    return lyric_monotonic_nanos() / 1000000;
}

static int last_error_contains(const char* needle) {
    char err[256];
    lyric_tls_last_error(err, sizeof(err));
    return strstr(err, needle) != NULL;
}

/* A connected loopback pair: `*server_fd` is the accepted end. */
static void loopback_pair(int* listen_fd, int* client_fd, int* server_fd) {
    *listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(*listen_fd >= 0);
    int port = lyric_sock_local_port(*listen_fd);
    *client_fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(*client_fd >= 0);
    *server_fd = lyric_sock_accept(*listen_fd);
    CHECK(*server_fd >= 0);
}

/* A plain read on a silent peer fails once the timeout expires instead of
 * blocking forever, and reports it as a timeout. */
static void test_sock_read_timeout(void) {
    CHECK(lyric_sock_set_timeouts(0, -1) == -1);
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    CHECK(lyric_sock_set_timeouts(server_fd, 200) == 0);
    uint8_t buf[16];
    int64_t start = mono_ms();
    CHECK(lyric_sock_read(server_fd, buf, sizeof(buf)) == -1);
    int64_t elapsed = mono_ms() - start;
    CHECK(elapsed >= 150 && elapsed < 3000);
    CHECK(last_error_contains("timed out"));
    /* 0 removes the limit again: data that is already queued still reads. */
    CHECK(lyric_sock_set_timeouts(server_fd, 0) == 0);
    CHECK(lyric_sock_write(client_fd, (const uint8_t*)"x", 1) == 1);
    CHECK(lyric_sock_read(server_fd, buf, sizeof(buf)) == 1);
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
}

typedef struct {
    int fd;
    volatile int64_t result;
} blocked_read_arg;

static void* blocked_reader(void* p) {
    blocked_read_arg* a = (blocked_read_arg*)p;
    uint8_t buf[16];
    a->result = lyric_sock_read(a->fd, buf, sizeof(buf));
    return NULL;
}

/* lyric_sock_shutdown wakes a read another thread is blocked in, with no
 * timeout set, on every target: Std.TcpHost.hostShutdown relies on it to stop
 * a server whose handler waits on an idle keep-alive connection. */
static void test_sock_shutdown_wakes_blocked_read(void) {
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    blocked_read_arg arg;
    arg.fd = server_fd;
    arg.result = 99;
    int64_t th = 0;
    lyric_thread_create(&th, blocked_reader, &arg);
    lyric_sleep_nanos(100 * 1000 * 1000); /* let the reader block */
    int64_t start = mono_ms();
    CHECK(lyric_sock_shutdown(server_fd, 2) == 0);
    lyric_thread_join(th, NULL);
    CHECK(mono_ms() - start < 3000);
    CHECK(arg.result <= 0);
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
}

/* The shutdown can also land before the reader has issued its recv (a
 * handler thread that has answered a request and not yet looped back to read
 * the next one): the read must still end, not block for good.  No sleep is
 * involved, so the order is fixed.  This is the window #8501's flaky
 * llvm_http_server_self_test item E fell into on Windows, where CancelIoEx
 * cancels only I/O already pending. */
static void test_sock_shutdown_before_read(void) {
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    CHECK(lyric_sock_shutdown(server_fd, 2) == 0);
    blocked_read_arg arg;
    arg.fd = server_fd;
    arg.result = 99;
    int64_t th = 0;
    lyric_thread_create(&th, blocked_reader, &arg);
    int64_t start = mono_ms();
    lyric_thread_join(th, NULL);
    CHECK(mono_ms() - start < 3000);
    CHECK(arg.result <= 0);
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
}

/* A client that connects and never sends a ClientHello: the server
 * handshake fails at the timeout rather than blocking its thread forever. */
static void test_tls_handshake_timeout(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    CHECK(server != NULL);
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    CHECK(lyric_sock_set_timeouts(server_fd, 200) == 0);
    int64_t start = mono_ms();
    void* conn = lyric_tls_server_accept(server, server_fd);
    int64_t elapsed = mono_ms() - start;
    CHECK(conn == NULL);
    CHECK(elapsed >= 150 && elapsed < 3000);
    CHECK(last_error_contains("timed out"));
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
    lyric_tls_ctx_free(server);
}

typedef struct {
    int listen_fd;
    void* server_ctx;
    int64_t read_result;
    int64_t elapsed_ms;
    int timed_out;
} tls_timeout_arg;

static void* tls_idle_server(void* p) {
    tls_timeout_arg* a = (tls_timeout_arg*)p;
    int fd = lyric_sock_accept(a->listen_fd);
    if (fd < 0) return NULL;
    set_timeout(fd);
    void* conn = lyric_tls_server_accept(a->server_ctx, fd);
    if (!conn) {
        lyric_sock_close(fd);
        return NULL;
    }
    lyric_sock_set_timeouts(fd, 200);
    uint8_t buf[64];
    int64_t start = mono_ms();
    a->read_result = lyric_tls_read(conn, buf, sizeof(buf));
    a->elapsed_ms = mono_ms() - start;
    a->timed_out = last_error_contains("timed out");
    lyric_tls_free(conn);
    lyric_sock_close(fd);
    return NULL;
}

/* After a completed handshake, a TLS read on an idle peer fails at the
 * timeout.  Before #7268 the WANT_READ retry loop turned the socket
 * timeout into another blocking read, so it never returned. */
static void test_tls_read_timeout(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(server != NULL && client != NULL);
    tls_timeout_arg a;
    memset(&a, 0, sizeof(a));
    a.listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(a.listen_fd >= 0);
    a.server_ctx = server;
    int port = lyric_sock_local_port(a.listen_fd);
    int64_t th = 0;
    lyric_thread_create(&th, tls_idle_server, &a);
    int fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(fd >= 0);
    set_timeout(fd);
    void* conn = lyric_tls_client_connect(client, fd, "localhost", "http/1.1");
    CHECK(conn != NULL);
    lyric_thread_join(th, NULL);
    CHECK(a.read_result == -1);
    CHECK(a.elapsed_ms >= 150 && a.elapsed_ms < 3000);
    CHECK(a.timed_out == 1);
    if (conn) lyric_tls_free(conn);
    lyric_sock_close(fd);
    lyric_sock_close(a.listen_fd);
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}


#if !defined(_WIN32)
/* ── Peer that closes early must not kill the process (issue #8460) ───────
 *
 * The peer connects and goes away with an RST (SO_LINGER 0).  The server
 * then keeps writing; the write that hits the dead socket must fail with
 * an error instead of raising a process-killing SIGPIPE.  SIGPIPE keeps
 * its default disposition throughout -- the runtime must not rely on the
 * process ignoring it. */
static void reset_close(int fd) {
    struct linger lg;
    lg.l_onoff = 1;
    lg.l_linger = 0;
    setsockopt(fd, SOL_SOCKET, SO_LINGER, &lg, sizeof(lg));
    lyric_sock_close(fd);
}

static void test_plain_write_after_peer_close(void) {
    signal(SIGPIPE, SIG_DFL);
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    int cfd = lyric_sock_connect("127.0.0.1", port);
    CHECK(cfd >= 0);
    int sfd = lyric_sock_accept(listen_fd);
    CHECK(sfd >= 0);
    set_timeout(sfd);
    reset_close(cfd);
    uint8_t chunk[1024];
    memset(chunk, 'x', sizeof(chunk));
    int64_t rc = 0;
    for (int i = 0; i < 2500 && rc >= 0; i++) {
        rc = lyric_sock_write(sfd, chunk, (int64_t)sizeof(chunk));
        usleep(2000);
    }
    CHECK(rc < 0);
    lyric_sock_close(sfd);
    lyric_sock_close(listen_fd);
}

static void* early_close_server(void* arg) {
    int listen_fd = *(int*)arg;
    int fd = lyric_sock_accept(listen_fd);
    if (fd < 0) return NULL;
    set_timeout(fd);
    void* server_ctx = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "");
    void* conn = lyric_tls_server_accept(server_ctx, fd);
    if (conn) {
        uint8_t chunk[1024];
        memset(chunk, 'x', sizeof(chunk));
        int64_t rc = 0;
        for (int i = 0; i < 2500 && rc >= 0; i++) {
            rc = lyric_tls_write(conn, chunk, (int64_t)sizeof(chunk));
            usleep(2000);
        }
        CHECK(rc < 0);
        lyric_tls_shutdown(conn);
        lyric_tls_free(conn);
    }
    lyric_tls_ctx_free(server_ctx);
    lyric_sock_close(fd);
    return NULL;
}

static void test_tls_write_after_peer_close(void) {
    signal(SIGPIPE, SIG_DFL);
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    int64_t th = 0;
    lyric_thread_create(&th, early_close_server, &listen_fd);

    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    int fd = lyric_sock_connect("127.0.0.1", port);
    CHECK(fd >= 0);
    set_timeout(fd);
    void* conn = lyric_tls_client_connect(client, fd, "localhost", "");
    CHECK(conn != NULL);
    if (conn) lyric_tls_free(conn);
    reset_close(fd);
    lyric_thread_join(th, NULL);
    lyric_sock_close(listen_fd);
    lyric_tls_ctx_free(client);
}
#endif /* !_WIN32: Windows has no SIGPIPE */

/* ── Non-blocking twins for the async I/O reactor (#8494, D405) ────────── */

typedef struct {
    int fd;
    int64_t want;
    int64_t got;
} DrainArgs;

static void* drain_peer(void* arg) {
    DrainArgs* a = (DrainArgs*)arg;
    uint8_t buf[16384];
    while (a->got < a->want) {
        int64_t n = lyric_sock_read(a->fd, buf, sizeof(buf));
        if (n <= 0) break;
        a->got += n;
    }
    return NULL;
}

/* A try-write sends at most LYRIC_SOCK_TRY_WRITE_CHUNK bytes and reports a full
 * send buffer as -2; a try-read with nothing to read reports 2.  The try-ops
 * may leave the socket non-blocking (Winsock), so the blocking forms must
 * still wait, write everything and read on the same socket afterwards. */
static void test_sock_try_ops(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    int client = lyric_sock_connect("127.0.0.1", port);
    CHECK(client >= 0);
    int server = lyric_sock_accept(listen_fd);
    CHECK(server >= 0);
    set_timeout(client);
    set_timeout(server);

    int32_t status = -1;
    LyricList* none = lyric_sock_try_read_bytes(server, 64, &status);
    CHECK(status == 2);
    CHECK(none->len == 0);
    lyric_release(none);

    LyricList* big = lyric_list_new(0);
    for (int i = 0; i < 4 * LYRIC_SOCK_TRY_WRITE_CHUNK; i++) lyric_list_push(big, (int64_t)(i & 0xff));
    int64_t first = lyric_sock_try_write_bytes(server, big, 0);
    CHECK(first > 0 && first <= LYRIC_SOCK_TRY_WRITE_CHUNK);
    /* Nobody reads the client side: the send buffer fills. */
    int64_t sent = first;
    int full = 0;
    int64_t fill_start = mono_ms();
    for (int i = 0; i < 100000 && !full; i++) {
        int64_t w = lyric_sock_try_write_bytes(server, big, 0);
        CHECK(w != -1);
        if (w == -2) {
            full = 1;
        } else {
            CHECK(w <= LYRIC_SOCK_TRY_WRITE_CHUNK);
            sent += w;
        }
    }
    CHECK(full);
    /* The full buffer is reported at once, not when the socket's 5 s send
     * timeout passes: macOS ignores send(MSG_DONTWAIT) on a full buffer. */
    CHECK(mono_ms() - fill_start < 2000);

    /* A blocking write on the same socket waits for the peer instead of failing. */
    enum { TAIL = 100000 };
    static uint8_t tail[TAIL];
    memset(tail, 7, sizeof tail);
    DrainArgs d = {client, sent + TAIL, 0};
    int64_t th = 0;
    lyric_thread_create(&th, drain_peer, &d);
    CHECK(lyric_sock_write(server, tail, TAIL) == TAIL);
    lyric_thread_join(th, NULL);
    CHECK(d.got == sent + TAIL);

    /* And a blocking read on it still waits for data. */
    const char* ping = "ping";
    CHECK(lyric_sock_write(client, (const uint8_t*)ping, 4) == 4);
    uint8_t buf[8];
    CHECK(lyric_sock_read(server, buf, sizeof buf) == 4);
    CHECK(memcmp(buf, ping, 4) == 0);

    lyric_release(big);
    lyric_sock_close(client);
    lyric_sock_close(server);
    lyric_sock_close(listen_fd);
}

/* ── Bounded operations (#9090) ───────────────────────────────────────── */

static int64_t deadline_in_ms(int64_t ms) {
    return lyric_monotonic_nanos() + ms * 1000000;
}

/* A bounded connect to a listener, by address and by name (the name goes
 * through the lookup thread), leaves a blocking socket that round-trips. */
static void test_connect_bounded_ok(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    const char* hosts[2] = {"127.0.0.1", "localhost"};
    for (int i = 0; i < 2; i++) {
        int fd = lyric_sock_connect_bounded(hosts[i], port, deadline_in_ms(5000), -1);
        CHECK(fd >= 0);
        int server_fd = lyric_sock_accept(listen_fd);
        CHECK(server_fd >= 0);
        CHECK(lyric_sock_write(fd, (const uint8_t*)"hi", 2) == 2);
        uint8_t buf[8];
        CHECK(lyric_sock_read(server_fd, buf, sizeof(buf)) == 2);
        /* Blocking again: a read with a socket timeout waits it out. */
        CHECK(lyric_sock_set_timeouts(fd, 100) == 0);
        int64_t start = mono_ms();
        CHECK(lyric_sock_read(fd, buf, sizeof(buf)) == -1);
        CHECK(mono_ms() - start >= 80);
        CHECK(last_error_contains("timed out"));
        lyric_sock_close(server_fd);
        lyric_sock_close(fd);
    }
    lyric_sock_close(listen_fd);
}

/* Refused, unresolvable and already-expired connects. */
static void test_connect_bounded_failures(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    int port = lyric_sock_local_port(listen_fd);
    lyric_sock_close(listen_fd); /* nothing listens on `port` now */
    CHECK(lyric_sock_connect_bounded("127.0.0.1", port, deadline_in_ms(5000), -1) == -1);
    CHECK(!last_error_contains("timed out"));
    CHECK(lyric_sock_connect_bounded("name.invalid", 80, deadline_in_ms(20000), -1) == -1);
    CHECK(last_error_contains("resolve"));
    CHECK(lyric_sock_connect_bounded("127.0.0.1", 70000, deadline_in_ms(1000), -1) == -1);
    /* A deadline that has passed fails as a deadline, whatever the peer. */
    CHECK(lyric_sock_connect_bounded("localhost", port, lyric_monotonic_nanos() - 1, -1) == -2);
    CHECK(last_error_contains("timed out"));
    /* A wake pipe that is already readable interrupts the lookup. */
    int rfd = -1, wfd = -1;
    CHECK(lyric_sock_wake_pipe_new(&rfd, &wfd) == 0);
    CHECK(lyric_sock_wake_pipe_signal(wfd) == 0);
    CHECK(lyric_sock_connect_bounded("localhost", port, 0, rfd) == -3);
    CHECK(last_error_contains("interrupted"));
    lyric_sock_close(rfd);
    lyric_sock_close(wfd);
}

/* ── Name lookups in flight are capped (#9137, D608) ───────────────────
 * A resolver that never answers leaves one abandoned helper thread per
 * attempt.  The lookup is swapped for one that blocks until released, so the
 * cap is reached without a real blocking resolver. */

/* LYRIC_RESOLVE_MAX_INFLIGHT in src/lyric_tls.c and src/lyric_sock_win32.c. */
#define RESOLVE_CAP 32

static int hook_release = 0;
static int hook_entered = 0;
static int hook_returned = 0;

#if defined(_WIN32)
extern int (*lyric_resolve_lookup_hook)(const char*, int32_t, int, ADDRINFOW**);
static int (*real_lookup)(const char*, int32_t, int, ADDRINFOW**);

static SRWLOCK hook_mu = SRWLOCK_INIT;
static CONDITION_VARIABLE hook_cv = CONDITION_VARIABLE_INIT;

static void hook_lock(void) { AcquireSRWLockExclusive(&hook_mu); }
static void hook_unlock(void) { ReleaseSRWLockExclusive(&hook_mu); }
static void hook_wait(void) { SleepConditionVariableSRW(&hook_cv, &hook_mu, INFINITE, 0); }
static void hook_wake_all(void) { WakeAllConditionVariable(&hook_cv); }
static void pause_ms(int ms) { Sleep((DWORD)ms); }

static int blocking_lookup(const char* host, int32_t port, int passive, ADDRINFOW** res) {
    (void)host;
    hook_lock();
    hook_entered++;
    while (!hook_release) hook_wait();
    hook_unlock();
    int rc = real_lookup("127.0.0.1", port, passive, res);
    hook_lock();
    hook_returned++;
    hook_unlock();
    return rc;
}

static void install_blocking_lookup(void) {
    real_lookup = lyric_resolve_lookup_hook;
    lyric_resolve_lookup_hook = blocking_lookup;
}
static void restore_lookup(void) { lyric_resolve_lookup_hook = real_lookup; }
#else
extern int (*lyric_resolve_lookup_hook)(const char*, const char*, const struct addrinfo*, struct addrinfo**);

static pthread_mutex_t hook_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t hook_cv = PTHREAD_COND_INITIALIZER;

static void hook_lock(void) { pthread_mutex_lock(&hook_mu); }
static void hook_unlock(void) { pthread_mutex_unlock(&hook_mu); }
static void hook_wait(void) { pthread_cond_wait(&hook_cv, &hook_mu); }
static void hook_wake_all(void) { pthread_cond_broadcast(&hook_cv); }
static void pause_ms(int ms) {
    struct timespec ts = {ms / 1000, (long)(ms % 1000) * 1000 * 1000};
    nanosleep(&ts, NULL);
}

static int blocking_lookup(const char* host, const char* port, const struct addrinfo* hints, struct addrinfo** res) {
    (void)host;
    hook_lock();
    hook_entered++;
    while (!hook_release) hook_wait();
    hook_unlock();
    int rc = getaddrinfo("127.0.0.1", port, hints, res);
    hook_lock();
    hook_returned++;
    hook_unlock();
    return rc;
}

static void install_blocking_lookup(void) { lyric_resolve_lookup_hook = blocking_lookup; }
static void restore_lookup(void) { lyric_resolve_lookup_hook = getaddrinfo; }
#endif

static void test_resolve_inflight_cap(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    install_blocking_lookup();

    /* Each lookup outlives its waiter's short deadline and stays in flight.
     * Helpers an earlier test abandoned may still be finishing and hold slots
     * too, so the cap is reached in at most RESOLVE_CAP + 1 calls. */
    int calls = 0;
    int capped = 0;
    while (calls <= RESOLVE_CAP && !capped) {
        int rc = lyric_sock_connect_bounded("held.invalid", port, deadline_in_ms(20), -1);
        if (rc == -1) {
            capped = 1;
            CHECK(last_error_contains("too many name lookups in flight"));
        } else {
            CHECK(rc == -2);
        }
        calls++;
    }
    CHECK(capped);

    /* A further name fails at once, whatever its deadline. */
    int64_t start = mono_ms();
    CHECK(lyric_sock_connect_bounded("held.invalid", port, deadline_in_ms(30000), -1) == -1);
    CHECK(mono_ms() - start < 5000);
    CHECK(last_error_contains("too many name lookups in flight"));

    /* An address literal never goes to a helper, so the cap does not touch it. */
    int fd = lyric_sock_connect_bounded("127.0.0.1", port, deadline_in_ms(5000), -1);
    CHECK(fd >= 0);
    int server_fd = lyric_sock_accept(listen_fd);
    CHECK(server_fd >= 0);
    lyric_sock_close(fd);
    lyric_sock_close(server_fd);

    /* Let the held lookups return: each frees its slot, and a name resolves. */
    hook_lock();
    hook_release = 1;
    hook_wake_all();
    hook_unlock();
    int resolved = -1;
    for (int attempt = 0; attempt < 500 && resolved < 0; attempt++) {
        resolved = lyric_sock_connect_bounded("released.invalid", port, deadline_in_ms(5000), -1);
        if (resolved < 0) {
            CHECK(last_error_contains("too many name lookups in flight"));
            pause_ms(10);
        }
    }
    CHECK(resolved >= 0);
    server_fd = lyric_sock_accept(listen_fd);
    CHECK(server_fd >= 0);
    lyric_sock_close(resolved);
    lyric_sock_close(server_fd);

    /* The abandoned helpers finish and free their jobs before the process
     * (and a leak checker) looks. */
    for (int attempt = 0; attempt < 500; attempt++) {
        hook_lock();
        int done = hook_returned == hook_entered;
        hook_unlock();
        if (done) break;
        pause_ms(10);
    }
    pause_ms(200);
    restore_lookup();
    lyric_sock_close(listen_fd);
}

/* A refused listener stops accepting at once (#9184), while its descriptor
 * stays valid to close. */
static void test_listener_refuse(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    CHECK(port > 0);
    CHECK(lyric_sock_listener_refuse(listen_fd) == 0);
    CHECK(lyric_sock_connect("127.0.0.1", port) < 0);
    CHECK(lyric_sock_listener_refuse(listen_fd) == 0);
    CHECK(lyric_sock_close(listen_fd) == 0);
}

#if defined(__linux__)
/* A connect that the peer never answers.  Linux drops a SYN that arrives
 * while the listener's accept queue is full, so once enough connections sit
 * unaccepted the next connect stays in progress: a blackhole on loopback,
 * with nothing outside the machine involved. */
static void test_connect_bounded_deadline(void) {
    int listen_fd = lyric_sock_listen("127.0.0.1", 0, 1);
    CHECK(listen_fd >= 0);
    int port = lyric_sock_local_port(listen_fd);
    int held[64];
    int n_held = 0;
    int stalled = 0;
    while (n_held < 64) {
        int64_t start = mono_ms();
        int fd = lyric_sock_connect_bounded("127.0.0.1", port, deadline_in_ms(300), -1);
        if (fd == -2) {
            CHECK(mono_ms() - start >= 290);
            CHECK(last_error_contains("timed out"));
            stalled = 1;
            break;
        }
        if (fd < 0) break;
        held[n_held++] = fd;
    }
    if (!stalled) {
        /* A kernel that never lets the queue overflow (a sandboxed network
         * stack) cannot show the stall; say so instead of passing silently. */
        printf("lyric_tls_test: the accept queue never filled (%d connections); "
               "the connect-deadline case did not run\n", n_held);
    } else {
        /* The same stalled connect is interrupted by its wake pipe. */
        int rfd = -1, wfd = -1;
        CHECK(lyric_sock_wake_pipe_new(&rfd, &wfd) == 0);
        CHECK(lyric_sock_wake_pipe_signal(wfd) == 0);
        int64_t start = mono_ms();
        CHECK(lyric_sock_connect_bounded("127.0.0.1", port, deadline_in_ms(5000), rfd) == -3);
        CHECK(mono_ms() - start < 3000);
        lyric_sock_close(rfd);
        lyric_sock_close(wfd);
    }
    for (int i = 0; i < n_held; i++) lyric_sock_close(held[i]);
    lyric_sock_close(listen_fd);
}
#endif

typedef struct {
    int write_fd;
    int delay_ms;
} delayed_signal_arg;

static void* delayed_signal(void* p) {
    delayed_signal_arg* a = (delayed_signal_arg*)p;
    lyric_sleep_nanos((int64_t)a->delay_ms * 1000000);
    lyric_sock_wake_pipe_signal(a->write_fd);
    return NULL;
}

/* A bounded plain read: data, end of stream, the deadline and the wake pipe. */
static void test_sock_read_bounded(void) {
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    int32_t status = -1;

    int64_t deadline = deadline_in_ms(200);
    int64_t start = mono_ms();
    LyricList* l = lyric_sock_read_bytes_bounded(server_fd, 16, deadline, -1, &status);
    CHECK(status == LYRIC_BOUNDED_DEADLINE);
    CHECK(lyric_monotonic_nanos() >= deadline);
    CHECK(mono_ms() - start < 3000);
    CHECK(l->len == 0);
    CHECK(last_error_contains("timed out"));
    lyric_release(l);

    int rfd = -1, wfd = -1;
    CHECK(lyric_sock_wake_pipe_new(&rfd, &wfd) == 0);
    delayed_signal_arg sig = {wfd, 100};
    int64_t th = 0;
    lyric_thread_create(&th, delayed_signal, &sig);
    start = mono_ms();
    l = lyric_sock_read_bytes_bounded(server_fd, 16, deadline_in_ms(10000), rfd, &status);
    CHECK(status == LYRIC_BOUNDED_INTERRUPTED);
    CHECK(mono_ms() - start < 3000);
    CHECK(last_error_contains("interrupted"));
    lyric_release(l);
    lyric_thread_join(th, NULL);
    lyric_sock_close(rfd);
    lyric_sock_close(wfd);

    CHECK(lyric_sock_write(client_fd, (const uint8_t*)"abc", 3) == 3);
    l = lyric_sock_read_bytes_bounded(server_fd, 16, deadline_in_ms(5000), -1, &status);
    CHECK(status == LYRIC_BOUNDED_OK);
    CHECK(list_equals_str(l, "abc"));
    lyric_release(l);

    /* No limits at all behaves as the blocking read. */
    CHECK(lyric_sock_write(client_fd, (const uint8_t*)"d", 1) == 1);
    l = lyric_sock_read_bytes_bounded(server_fd, 16, 0, -1, &status);
    CHECK(status == LYRIC_BOUNDED_OK);
    CHECK(list_equals_str(l, "d"));
    lyric_release(l);

    lyric_sock_close(client_fd);
    l = lyric_sock_read_bytes_bounded(server_fd, 16, deadline_in_ms(5000), -1, &status);
    CHECK(status == LYRIC_BOUNDED_OK);
    CHECK(l->len == 0);
    lyric_release(l);
    lyric_sock_close(server_fd);
    lyric_sock_close(listen_fd);
}

/* A bounded plain write to a peer that never reads stops at the deadline
 * once the socket buffers are full. */
static void test_sock_write_bounded(void) {
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    LyricList* small = list_of_bytes("ping");
    CHECK(lyric_sock_write_bytes_bounded(client_fd, small, deadline_in_ms(5000), -1) == LYRIC_BOUNDED_OK);
    lyric_release(small);
    LyricList* big = lyric_list_new(0);
    for (int i = 0; i < 16 * 1024 * 1024; i++) lyric_list_push(big, (int64_t)(i & 0xff));
    int64_t deadline = deadline_in_ms(300);
    int64_t start = mono_ms();
    /* Winsock takes one send of any size while the send buffer is empty, so
     * the first write can succeed there; the buffers are full for the next. */
    int32_t outcome = LYRIC_BOUNDED_OK;
    for (int i = 0; i < 8 && outcome == LYRIC_BOUNDED_OK; i++) {
        outcome = lyric_sock_write_bytes_bounded(client_fd, big, deadline, -1);
    }
    CHECK(outcome == LYRIC_BOUNDED_DEADLINE);
    CHECK(lyric_monotonic_nanos() >= deadline);
    CHECK(mono_ms() - start < 5000);
    CHECK(last_error_contains("timed out"));
    lyric_release(big);
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
}

/* Whether a bounded read on the silent `fd` is interrupted by `wake_fd`
 * within 50 ms, which is how a signalled wake pipe shows. */
static int wake_is_signalled(int fd, int wake_fd) {
    int32_t status = -1;
    LyricList* l = lyric_sock_read_bytes_bounded(fd, 1, deadline_in_ms(50), wake_fd, &status);
    lyric_release(l);
    CHECK(status == LYRIC_BOUNDED_INTERRUPTED || status == LYRIC_BOUNDED_DEADLINE);
    return status == LYRIC_BOUNDED_INTERRUPTED;
}

/* lyric_cancel_wake_signal reaches the pipes registered under its key only. */
static void test_cancel_wake_registry(void) {
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    int key_a = 0, key_b = 0;
    int ra = -1, wa = -1, rb = -1, wb = -1;
    CHECK(lyric_sock_wake_pipe_new(&ra, &wa) == 0);
    CHECK(lyric_sock_wake_pipe_new(&rb, &wb) == 0);
    lyric_cancel_wake_register(&key_a, wa);
    lyric_cancel_wake_register(&key_b, wb);
    lyric_cancel_wake_signal(&key_a);
    CHECK(wake_is_signalled(server_fd, ra));
    CHECK(!wake_is_signalled(server_fd, rb));
    lyric_cancel_wake_unregister(&key_b, wb);
    lyric_cancel_wake_signal(&key_b);
    CHECK(!wake_is_signalled(server_fd, rb));
    lyric_cancel_wake_unregister(&key_a, wa);
    lyric_cancel_wake_signal(&key_a); /* no entry left: nothing to write to */
    lyric_sock_close(ra);
    lyric_sock_close(wa);
    lyric_sock_close(rb);
    lyric_sock_close(wb);
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
}

/* A server that accepts the TCP connection and never answers the
 * ClientHello: the bounded client handshake ends at its deadline, and at
 * once when its wake pipe is signalled. */
static void test_tls_connect_bounded_stalled(void) {
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    int32_t status = -1;
    int64_t deadline = deadline_in_ms(200);
    int64_t start = mono_ms();
    void* conn = lyric_tls_client_connect_bounded(client, client_fd, "localhost", "http/1.1", deadline, -1, &status);
    CHECK(conn == NULL);
    CHECK(status == LYRIC_BOUNDED_DEADLINE);
    CHECK(lyric_monotonic_nanos() >= deadline);
    CHECK(mono_ms() - start < 3000);
    CHECK(last_error_contains("timed out"));
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);

    loopback_pair(&listen_fd, &client_fd, &server_fd);
    int rfd = -1, wfd = -1;
    CHECK(lyric_sock_wake_pipe_new(&rfd, &wfd) == 0);
    delayed_signal_arg sig = {wfd, 100};
    int64_t th = 0;
    lyric_thread_create(&th, delayed_signal, &sig);
    start = mono_ms();
    conn = lyric_tls_client_connect_bounded(client, client_fd, "localhost", "http/1.1", deadline_in_ms(10000), rfd,
                                            &status);
    CHECK(conn == NULL);
    CHECK(status == LYRIC_BOUNDED_INTERRUPTED);
    CHECK(mono_ms() - start < 3000);
    lyric_thread_join(th, NULL);
    lyric_sock_close(rfd);
    lyric_sock_close(wfd);
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
    lyric_tls_ctx_free(client);
}

/* The unbounded client handshake against the same silent server, under a
 * socket timeout: it fails at the timeout and says so, as the server side
 * does (test_tls_handshake_timeout). */
static void test_tls_client_handshake_socket_timeout(void) {
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(client != NULL);
    int listen_fd, client_fd, server_fd;
    loopback_pair(&listen_fd, &client_fd, &server_fd);
    CHECK(lyric_sock_set_timeouts(client_fd, 200) == 0);
    int64_t start = mono_ms();
    void* conn = lyric_tls_client_connect(client, client_fd, "localhost", "http/1.1");
    int64_t elapsed = mono_ms() - start;
    CHECK(conn == NULL);
    CHECK(elapsed >= 150 && elapsed < 3000);
    CHECK(last_error_contains("timed out"));
    lyric_sock_close(server_fd);
    lyric_sock_close(client_fd);
    lyric_sock_close(listen_fd);
    lyric_tls_ctx_free(client);
}

typedef struct {
    int listen_fd;
    void* server_ctx;
    int stall_ms; /* how long the server stays silent after the handshake */
    int answered;
} tls_slow_arg;

/* Handshakes, reads the request, stays silent for `stall_ms`, then answers. */
static void* tls_slow_server(void* p) {
    tls_slow_arg* a = (tls_slow_arg*)p;
    int fd = lyric_sock_accept(a->listen_fd);
    if (fd < 0) return NULL;
    set_timeout(fd);
    void* conn = lyric_tls_server_accept(a->server_ctx, fd);
    if (!conn) {
        lyric_sock_close(fd);
        return NULL;
    }
    uint8_t buf[256];
    if (lyric_tls_read(conn, buf, sizeof(buf)) > 0) {
        lyric_sleep_nanos((int64_t)a->stall_ms * 1000000);
        if (lyric_tls_write(conn, (const uint8_t*)RESPONSE, (int64_t)strlen(RESPONSE)) > 0) a->answered = 1;
    }
    lyric_tls_shutdown(conn);
    lyric_tls_free(conn);
    lyric_sock_close(fd);
    return NULL;
}

/* The bounded handshake, write and read against a real TLS server: a
 * round trip within the limits, then a read the server answers too late. */
static void test_tls_bounded_io(void) {
    void* server = lyric_tls_server_new(SERVER_CRT, SERVER_KEY, 12, "", 0, "http/1.1");
    void* client = lyric_tls_client_new(CA_CRT, 12, 0);
    CHECK(server != NULL && client != NULL);
    for (int round = 0; round < 2; round++) {
        tls_slow_arg a;
        memset(&a, 0, sizeof(a));
        a.listen_fd = lyric_sock_listen("127.0.0.1", 0, 16);
        a.server_ctx = server;
        a.stall_ms = round == 0 ? 50 : 1500;
        int port = lyric_sock_local_port(a.listen_fd);
        int64_t th = 0;
        lyric_thread_create(&th, tls_slow_server, &a);
        int fd = lyric_sock_connect_bounded("127.0.0.1", port, deadline_in_ms(5000), -1);
        CHECK(fd >= 0);
        int32_t status = -1;
        void* conn = lyric_tls_client_connect_bounded(client, fd, "localhost", "http/1.1", deadline_in_ms(5000), -1,
                                                      &status);
        CHECK(conn != NULL);
        CHECK(status == LYRIC_BOUNDED_OK);
        if (conn) {
            LyricList* req = list_of_bytes(REQUEST);
            CHECK(lyric_tls_write_bytes_bounded(conn, fd, req, deadline_in_ms(5000), -1) == LYRIC_BOUNDED_OK);
            lyric_release(req);
            int64_t deadline = deadline_in_ms(round == 0 ? 5000 : 300);
            int64_t start = mono_ms();
            LyricList* got = lyric_tls_read_bytes_bounded(conn, fd, 256, deadline, -1, &status);
            if (round == 0) {
                CHECK(status == LYRIC_BOUNDED_OK);
                CHECK(list_equals_str(got, RESPONSE));
                lyric_release(got);
                /* The peer's close_notify is a clean end of stream. */
                got = lyric_tls_read_bytes_bounded(conn, fd, 256, deadline_in_ms(5000), -1, &status);
                CHECK(status == LYRIC_BOUNDED_OK);
                CHECK(got->len == 0);
            } else {
                CHECK(status == LYRIC_BOUNDED_DEADLINE);
                CHECK(lyric_monotonic_nanos() >= deadline);
                CHECK(mono_ms() - start < 1400);
                CHECK(last_error_contains("timed out"));
                CHECK(got->len == 0);
            }
            lyric_release(got);
            lyric_tls_free(conn);
        }
        lyric_sock_close(fd);
        lyric_thread_join(th, NULL);
        lyric_sock_close(a.listen_fd);
    }
    lyric_tls_ctx_free(server);
    lyric_tls_ctx_free(client);
}

#if !defined(_WIN32)
/* #10349: a program that returns from `main` while its server threads are
 * still handshaking must not have OpenSSL torn down under them.  OpenSSL's
 * own atexit handler (OPENSSL_cleanup) frees library state that other threads
 * are using, which aborted the native serve_tls suite with "double free or
 * corruption".  The check runs from an atexit handler registered before
 * OpenSSL is first used, so it runs after anything OpenSSL registered: a
 * context can still be made there only if OpenSSL was not cleaned up. */
static void check_openssl_usable_at_exit(void) {
    void* ctx = lyric_tls_client_new(CA_CRT, 12, 0);
    if (!ctx) {
        fprintf(stderr, "FAIL: OpenSSL was torn down before the last atexit handler\n");
        _exit(1);
    }
    lyric_tls_ctx_free(ctx);
}

static void test_exit_leaves_openssl_usable(void) {
    fflush(stdout);
    fflush(stderr);
    pid_t pid = fork();
    CHECK(pid >= 0);
    if (pid == 0) {
        /* No OpenSSL 3.x: nothing to tear down (the TLS scenarios say so). */
        if (!lyric_tls_available()) _exit(0);
        if (atexit(check_openssl_usable_at_exit) != 0) _exit(1);
        void* ctx = lyric_tls_client_new(CA_CRT, 12, 0);
        if (!ctx) _exit(1);
        lyric_tls_ctx_free(ctx);
        exit(0);
    }
    int status = 0;
    CHECK(waitpid(pid, &status, 0) == pid);
    CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0);
}
#endif

int main(void) {
#if !defined(_WIN32)
    /* First, before this process loads OpenSSL: the child loads it itself. */
    test_exit_leaves_openssl_usable();
#endif
    test_plain_roundtrip();
    test_sock_peer_string();
    test_alpn_string_null_conn();
    test_sock_bytes_roundtrip();
    test_sock_write_bytes_edge_cases();
    test_sock_try_ops();
    test_accept_interruptible_normal();
    test_accept_interruptible_wakeup();
    test_accept_interruptible_presignaled();
    test_accept_interruptible_double_signal();
    test_sock_read_timeout();
    test_sock_shutdown_wakes_blocked_read();
    test_sock_shutdown_before_read();
    test_listener_refuse();
    test_connect_bounded_ok();
    test_connect_bounded_failures();
    test_resolve_inflight_cap();
#if defined(__linux__)
    test_connect_bounded_deadline();
#endif
    test_sock_read_bounded();
    test_sock_write_bounded();
    test_cancel_wake_registry();

    if (!lyric_tls_available()) {
        char err[256];
        lyric_tls_last_error(err, sizeof(err));
        printf("lyric_tls_test: OpenSSL 3.x unavailable (%s); TLS scenarios skipped\n", err);
        printf(failures == 0 ? "lyric_tls_test: plain-socket tests passed\n"
                             : "lyric_tls_test: FAILURES\n");
        return failures == 0 ? 0 : 1;
    }

    test_tls_server_auth();
    test_tls_server_chain();
    test_multi_anchor_ca_bundle();
    test_tls_client_additive_ca();
    test_tls_client_additive_requires_ca();
    test_tls_tls13_floor();
    test_mtls_accept();
    test_mtls_optional_no_client_cert();
    test_client_ctx_freed_after_connect();
    test_mtls_reject_no_client_cert();
    test_hostname_mismatch_rejected();
    test_empty_host_refused();
    test_insecure_skip_verify();
#if !defined(_WIN32)
    test_alpn_empty_client_list_guard();
#endif
    test_alpn_no_overlap_handshake();
    test_server_require_client_cert_without_ca();
    test_validate_cert_pem();
    test_validate_key_pem();
    test_validate_identity_pem();
    test_last_error_string();
    test_alpn_string();
#if !defined(_WIN32)
    test_plain_write_after_peer_close();
    test_tls_write_after_peer_close();
#endif
    test_tls_bytes_roundtrip();
    test_tls_handshake_timeout();
    test_tls_read_timeout();
    test_tls_connect_bounded_stalled();
    test_tls_client_handshake_socket_timeout();
    test_tls_bounded_io();

    if (failures == 0) {
        printf("lyric_tls_test: all tests passed\n");
        return 0;
    }
    fprintf(stderr, "lyric_tls_test: %d failure(s)\n", failures);
    return 1;
}
