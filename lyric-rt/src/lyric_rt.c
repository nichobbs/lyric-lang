/* lyric_rt.c — ARC core: alloc, retain, release, panic.
 * Spec: native/plan/04-arc-design.md.
 */
/* For `_longjmp`, which strict C11 headers do not declare. */
#ifndef _DEFAULT_SOURCE
#define _DEFAULT_SOURCE 1
#endif
/* Panics here are raised with no lock held: they may recover in a guarded call. */
#define LYRIC_PANIC_RECOVERABLE
#include "lyric_rt.h"

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* The symbol's name carries the version: a bump of LYRIC_RT_ABI renames it (and
 * Lyric.LlvmIr.runtimeAbiVersion moves with them; scripts/ci/native-prebuilt-link-e2e.sh checks all three). */
_Static_assert(LYRIC_RT_ABI == 1, "rename lyric_rt_abi_v<N> with LYRIC_RT_ABI");
const int32_t lyric_rt_abi_v1 = LYRIC_RT_ABI;

/* Weakly-declared rather than pulled in via <sanitizer/lsan_interface.h>
 * behind a __SANITIZE_ADDRESS__/__has_feature(address_sanitizer) compile-
 * time guard on THIS translation unit's own flags: lyric_rt.a is built
 * ONCE (`make -C lyric-rt`, no -fsanitize=address) and then statically
 * linked into every --target native binary, ASan-instrumented or not, so a
 * compile-time check here can never see whether the DOWNSTREAM final link
 * will actually pull in the ASan/LeakSanitizer runtime -- confirmed by
 * direct repro: that compile-time guard made lyric_lsan_ignore_leak a
 * permanent no-op in every real ASan self-test binary, since lyric_rt.o
 * itself is never compiled with the sanitizer flag. A weak declaration
 * resolves to the real LSan function only when the FINAL link actually
 * adds -fsanitize=address (pulling in the sanitizer runtime that defines
 * it); otherwise the symbol resolves to NULL, so this stays a safe no-op
 * in a plain (non-ASan) native build without needing to link against the
 * sanitizer runtime at all. */
#if defined(__APPLE__)
/* Mach-O's linker rejects an undefined weak reference in a static archive
 * ("Undefined symbols") unless every final link passes -U, so on macOS the
 * sanitizer runtime (a dylib that exports the function) is looked up at run
 * time instead. */
#include <dlfcn.h>
#elif !defined(_WIN32)
extern void __lsan_ignore_object(const void* p) __attribute__((weak));
#endif

/* Bytes this thread has requested from lyric_alloc since it started: every
 * heap object, collection and string buffer Lyric code allocates.  Read by
 * `Std.Bench.allocatedBytes` to report allocation per benchmark run. */
static _Thread_local uint64_t lyric_allocated_bytes = 0;

void* lyric_alloc(uint64_t size) {
    if ((int64_t)size < 0 || size > (uint64_t)(SIZE_MAX / 2)) {
        fputs("lyric: allocation size overflow\n", stderr);
        abort();
    }
    void* p = malloc((size_t)size);
    if (!p) {
        fputs("lyric: out of memory\n", stderr);
        abort();
    }
    lyric_allocated_bytes += size;
    return p;
}

int64_t lyric_rt_allocated_bytes(void) {
    return (int64_t)lyric_allocated_bytes;
}

/* Free a raw buffer obtained from lyric_alloc that is NOT an ARC object with a
 * header (e.g. a protected type's runtime-sized pthread_mutex_t buffer, which
 * is pointed to by the object rather than embedded — see D-N-017). ARC objects
 * are freed by lyric_release, never this.  No-op on NULL (guarded explicitly
 * for consistency with lyric_retain/lyric_release, though free(NULL) is a
 * C-standard no-op). */
void lyric_free(void* p) {
    if (!p) return;
    free(p);
}

/* Destroy and free a lock slot a kernel malloc'd for a `Std.HttpServerHost.Mutex`
 * (lyric_malloc_raw + lyric_mutex_init).  The destructor of the opaque type
 * calls it when the last reference drops (`@nativeDtor`, D283), and the
 * explicit early release calls it on the pointer it takes out of the object,
 * so it must accept NULL. */
void lyric_mutex_free(void* m) {
    if (!m) return;
    lyric_mutex_destroy(m);
    free(m);
}

/* The same for a `Std.HttpServerHost.Semaphore` slot (lyric_sem_init). */
void lyric_sem_free(void* s) {
    if (!s) return;
    lyric_sem_destroy(s);
    free(s);
}

/* Mark a raw lyric_alloc/malloc'd block as a deliberate, provably-safe
 * "leak" LeakSanitizer should not report. Two callers, each a small,
 * bounded, disclosed, PROVEN-safe retention where the alternative is a
 * real memory-safety bug, not a general-purpose "hide a leak" escape
 * hatch:
 *
 * 1. (issue #6802) `_kernel_native/http_server.l`'s `stopListener`, for
 *    the queue mutex/semaphore buffer when a caller-owned puller thread
 *    is still genuinely parked inside a blocking wait on it. Freeing in
 *    that situation would be a real use-after-free the instant that
 *    thread resumed; NOT freeing at all is safe (that thread can never
 *    receive a legitimate item again once the listener has fully torn
 *    down, so it stays parked for the rest of the process's life without
 *    ever touching invalid memory) but is still, from LeakSanitizer's
 *    pointer-reachability analysis, indistinguishable from an accidental
 *    leak -- confirmed by direct repro, not assumed: a genuinely
 *    still-blocked thread's own stack frame does NOT reliably keep this
 *    project's condvar-backed semaphore's backing pointer in a form
 *    LSan's scanner recognizes as reachable.
 * 2. (issue #6975) `lyric_process_piped_close` (`lyric_process.c`): a
 *    genuinely idempotent close needs a `closed` guard flag to still be
 *    valid, readable memory on a second call, which is incompatible with
 *    actually free()'ing the handle struct on the first call -- there is
 *    no way to test "was this pointer already freed" by dereferencing
 *    that same pointer. The struct is small and fixed-size, so retaining
 *    it once per piped-process handle for the rest of the process's life
 *    is the bounded trade-off, not the fds/line-buffer it still fully
 *    releases on first close.
 *
 * A no-op in a non-ASan build (the interface only exists when linked in). */
void lyric_lsan_ignore_leak(void* p) {
#if defined(_WIN32)
    /* LeakSanitizer does not run on Windows. */
    (void)p;
#elif defined(__APPLE__)
    typedef void (*lsan_ignore_fn)(const void*);
    static _Atomic(lsan_ignore_fn) resolved = NULL;
    static atomic_int looked_up = 0;
    if (!p) return;
    lsan_ignore_fn fn = atomic_load_explicit(&resolved, memory_order_acquire);
    if (!fn && !atomic_load_explicit(&looked_up, memory_order_acquire)) {
        fn = (lsan_ignore_fn)dlsym(RTLD_DEFAULT, "__lsan_ignore_object");
        atomic_store_explicit(&resolved, fn, memory_order_release);
        atomic_store_explicit(&looked_up, 1, memory_order_release);
    }
    if (fn) fn(p);
#else
    if (p && __lsan_ignore_object) {
        __lsan_ignore_object(p);
    }
#endif
}

void lyric_retain(void* obj) {
    if (!obj) return;
    LyricObjectHeader* h = (LyricObjectHeader*)obj;
    int32_t current = atomic_load_explicit(&h->rc, memory_order_relaxed);
    if (current == INT32_MAX) return; /* static object */
    /* relaxed suffices: the caller already holds a strong reference, so
     * the object is alive and no ordering with other memory is needed. */
    atomic_fetch_add_explicit(&h->rc, 1, memory_order_relaxed);
}

void lyric_release(void* obj) {
    if (!obj) return;
    LyricObjectHeader* h = (LyricObjectHeader*)obj;
    int32_t current = atomic_load_explicit(&h->rc, memory_order_relaxed);
    if (current == INT32_MAX) return; /* static object */
    if (atomic_fetch_sub_explicit(&h->rc, 1, LYRIC_RC_DEC_ORDER) == 1) {
        /* The acquire fence pairs with the release decrement so every
         * write made by other threads (while they held their strong
         * refs) is visible to the destructor. */
        atomic_thread_fence(memory_order_acquire);
        if (h->dtor) h->dtor(obj);
        /* Strong count hit zero: the destructor has run and the payload is
         * dead, but a NativeWeak may still be observing the header.  Drop the
         * implicit weak count rather than freeing here; lyric_weak_release
         * performs the free once the last weak reference is also gone (which,
         * absent any live NativeWeak, is right now). */
        lyric_weak_release(obj);
    }
}

/* Reinterpret a raw pointer as its bit-identical 64-bit integer value and
 * back — pure `ptrtoint`/`inttoptr`, no dereference. Lets a `.l` file
 * store a pointer it does not otherwise own the layout of (e.g. a
 * retained closure's environment pointer) as the `Long` this codebase's
 * own "Long-as-pointer-handle" idiom already uses for every other
 * long-lived native handle (`ServerQueue.mutex`, `Conn.tlsConnHandle`,
 * etc., all documented in `_kernel_native/tcp_host.l`'s module header):
 * the N0100 mode-checker rule rejects a `NativePtr[T]` record/union
 * field unconditionally ("heap storage outlives any frame"), so a
 * pointer that must survive past the frame that produced it has nowhere
 * else to live. */
int64_t lyric_ptr_to_long(void* p) {
    return (int64_t)(intptr_t)p;
}

void* lyric_long_to_ptr(int64_t v) {
    return (void*)(intptr_t)v;
}

#if !defined(_WIN32) && !defined(__wasi__)
/* ── Panic trap (Std.PanicTrapHost, D608) ──────────────────────────────
 * `--target native` cannot unwind (D-N-003), so `Std.Testing.assertPanics`
 * runs its body in a forked child.  Only the child ever sets the fd; a panic
 * there reports its message down the pipe and ends the child, never the
 * parent.  Written by lyric_panic_trap_enter in the child before the body
 * runs, read by lyric_panic_msg (possibly on a thread the body started). */
#include <errno.h>
#include <signal.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <unistd.h>
#include <fcntl.h>

#define LYRIC_PANIC_TRAP_STATUS 113
#define LYRIC_PANIC_TRAP_MAX_MESSAGE (1 << 20)

static volatile int lyric_panic_trap_fd = -1;

static void lyric_panic_trap_write_all(int fd, const char* p, size_t n) {
    while (n > 0) {
        ssize_t w = write(fd, p, n);
        if (w < 0) {
            if (errno == EINTR) continue;
            return;
        }
        p += (size_t)w;
        n -= (size_t)w;
    }
}

/* Defined with the guard records below. */
static void lyric_guard_forget(void);

static _Noreturn void lyric_panic_trap_report(int fd, const char* msg) {
    lyric_panic_trap_fd = -1;
    if (!msg) msg = "";
    size_t n = strlen(msg);
    if (n > LYRIC_PANIC_TRAP_MAX_MESSAGE) n = LYRIC_PANIC_TRAP_MAX_MESSAGE;
    lyric_panic_trap_write_all(fd, "P", 1);
    lyric_panic_trap_write_all(fd, msg, n);
    fflush(NULL);
    _exit(LYRIC_PANIC_TRAP_STATUS);
}

static int lyric_panic_trap_cloexec_pipe(int fds[2]) {
    if (pipe(fds) != 0) return -1;
    for (int i = 0; i < 2; i++) {
        int fl = fcntl(fds[i], F_GETFD);
        if (fl < 0 || fcntl(fds[i], F_SETFD, fl | FD_CLOEXEC) < 0) {
            close(fds[0]);
            close(fds[1]);
            return -1;
        }
    }
    return 0;
}

int64_t lyric_panic_trap_enter(void) {
    int fds[2];
    if (lyric_panic_trap_cloexec_pipe(fds) != 0) return -1;
    fflush(NULL);
    pid_t pid = fork();
    if (pid < 0) {
        close(fds[0]);
        close(fds[1]);
        return -2;
    }
    if (pid == 0) {
        close(fds[0]);
        lyric_panic_trap_fd = fds[1];
        /* A `try` or guarded call around the trap belongs to the parent: a panic here must end the child, not
         * return into a copy of the caller's frames. */
        lyric_guard_forget();
        return 0;
    }
    close(fds[1]);
    return ((int64_t)pid << 32) | (int64_t)(uint32_t)fds[0];
}

_Noreturn void lyric_panic_trap_child_done(void) {
    fflush(NULL);
    _exit(0);
}

static LyricString* lyric_panic_trap_result(char kind, const char* text, size_t n) {
    uint8_t* buf = (uint8_t*)malloc(n + 1);
    if (!buf) lyric_panic_msg("out of memory reading a trapped panic", "lyric_rt.c", __LINE__);
    buf[0] = (uint8_t)kind;
    if (n) memcpy(buf + 1, text, n);
    LyricString* s = lyric_string_from_literal(buf, (int64_t)(n + 1));
    free(buf);
    return s;
}

LyricString* lyric_panic_trap_join(int64_t handle) {
    pid_t pid = (pid_t)(handle >> 32);
    int fd = (int)(uint32_t)(handle & 0xFFFFFFFF);
    size_t cap = 256, len = 0;
    char* buf = (char*)malloc(cap);
    if (!buf) lyric_panic_msg("out of memory reading a trapped panic", "lyric_rt.c", __LINE__);
    for (;;) {
        if (len == cap) {
            if (cap >= (size_t)LYRIC_PANIC_TRAP_MAX_MESSAGE + 2) {
                /* Keep draining so the child never blocks on a full pipe. */
                char sink[4096];
                ssize_t r = read(fd, sink, sizeof sink);
                if (r < 0 && errno == EINTR) continue;
                if (r <= 0) break;
                continue;
            }
            cap *= 2;
            char* nb = (char*)realloc(buf, cap);
            if (!nb) {
                free(buf);
                lyric_panic_msg("out of memory reading a trapped panic", "lyric_rt.c", __LINE__);
            }
            buf = nb;
        }
        ssize_t r = read(fd, buf + len, cap - len);
        if (r < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (r == 0) break;
        len += (size_t)r;
    }
    close(fd);
    int status = 0;
    pid_t w;
    while ((w = waitpid(pid, &status, 0)) < 0 && errno == EINTR) {
    }
    LyricString* out;
    char text[160];
    if (w < 0) {
        out = lyric_panic_trap_result('F', "the isolated process could not be waited for", 44);
    } else if (WIFEXITED(status) && WEXITSTATUS(status) == 0 && len == 0) {
        out = lyric_panic_trap_result('R', "", 0);
    } else if (WIFEXITED(status) && WEXITSTATUS(status) == LYRIC_PANIC_TRAP_STATUS && len >= 1 && buf[0] == 'P') {
        out = lyric_panic_trap_result('P', buf + 1, len - 1);
    } else if (WIFEXITED(status)) {
        int n = snprintf(text, sizeof text, "the body ended the process with exit status %d instead of panicking",
                         WEXITSTATUS(status));
        out = lyric_panic_trap_result('F', text, (size_t)n);
    } else {
        int n = snprintf(text, sizeof text, "the body crashed with signal %d, which is not a panic",
                         WTERMSIG(status));
        out = lyric_panic_trap_result('F', text, (size_t)n);
    }
    free(buf);
    return out;
}
#else
/* No fork on this target.  Windows returns -4: Std.PanicTrapHost runs the body
 * inside `try`/`catch Bug` instead (D1693).  wasm32-wasi returns -3: nothing
 * there can be recovered, and the assertion fails saying so. */
int64_t lyric_panic_trap_enter(void) {
#if defined(_WIN32)
    return -4;
#else
    return -3;
#endif
}

_Noreturn void lyric_panic_trap_child_done(void) {
    abort();
}

LyricString* lyric_panic_trap_join(int64_t handle) {
    (void)handle;
    abort();
}
#endif

/* ── Guarded calls (D1509) ─────────────────────────────────────────────
 * See lyric_rt.h.  The recovery record lives on the guarded call's own frame;
 * `tl_guard` is the innermost one for this thread, NULL when none is active or
 * while it is hidden (lyric_guard_shadow_enter).  `tl_held` lists the Lyric
 * mutexes this thread locked while a record was active, so a recovery can
 * release what the abandoned frames still held. */
#if !defined(__wasi__)
#include <setjmp.h>

/* Locks tracked per thread while a guarded call is active. More than this and a panic inside the
 * call aborts instead of recovering (the table could no longer say what to release). Kept below
 * ThreadSanitizer's own cap of 64 held locks per thread. */
#define LYRIC_GUARD_HELD_MAX 32
#define LYRIC_GUARD_MESSAGE_MAX 512
/* A pointer no record can have: the guarded call's own entry is not a foreign
 * frame, so its trampoline must not hide the record. */
#define LYRIC_GUARD_ENTERING ((void*)(intptr_t)1)

typedef struct lyric_guard_rec {
    struct lyric_guard_rec* prev;
    int held_mark;
    int from_try; /* a compiled `try`: on the heap, entered with `_setjmp` by the compiled frame */
    char* message; /* the raw panic message of a recovered `try`, taken by lyric_try_caught */
    const char* file; /* where that panic was raised, for lyric_try_rethrow */
    int32_t line;
    jmp_buf env;
} lyric_guard_rec;

typedef struct {
    void* m; /* NULL for the process-wide gate */
} lyric_guard_held;

static _Thread_local lyric_guard_rec* tl_guard = NULL;
static _Thread_local int tl_guard_entering = 0;
static _Thread_local lyric_guard_held tl_held[LYRIC_GUARD_HELD_MAX];
static _Thread_local int tl_held_n = 0;
static _Thread_local int tl_held_overflow = 0;
static _Thread_local char tl_guard_message[LYRIC_GUARD_MESSAGE_MAX];
/* The record of the `try` whose handler is about to run: set by the recovery, freed by lyric_try_caught. */
static _Thread_local lyric_guard_rec* tl_caught = NULL;
/* The message of the panic lyric_try_rethrow raised last: alive until the recovery it reaches has copied it. */
static _Thread_local char* tl_rethrown = NULL;
/* How many shadows hide records that are still live (and whose lock table entries must be kept). */
static _Thread_local int tl_shadowed = 0;

static void lyric_guard_push_held(void* m) {
    if (!tl_guard) return;
    if (tl_held_n >= LYRIC_GUARD_HELD_MAX) {
        tl_held_overflow = 1;
        return;
    }
    tl_held[tl_held_n++].m = m;
}

static void lyric_guard_pop_held(void* m) {
    if (!tl_guard) return;
    for (int i = tl_held_n - 1; i >= tl_guard->held_mark; i--) {
        if (tl_held[i].m == m) {
            for (int j = i; j + 1 < tl_held_n; j++) tl_held[j] = tl_held[j + 1];
            tl_held_n--;
            return;
        }
    }
}

void lyric_guard_note_lock(void* m) { lyric_guard_push_held(m); }
void lyric_guard_note_unlock(void* m) { lyric_guard_pop_held(m); }
void lyric_guard_note_gate_lock(void) { lyric_guard_push_held(NULL); }
void lyric_guard_note_gate_unlock(void) { lyric_guard_pop_held(NULL); }

void* lyric_guard_shadow_enter(void) {
    if (tl_guard_entering) {
        tl_guard_entering = 0;
        return LYRIC_GUARD_ENTERING;
    }
    lyric_guard_rec* saved = tl_guard;
    if (saved) tl_shadowed++;
    tl_guard = NULL;
    return saved;
}

void lyric_guard_shadow_leave(void* saved) {
    if (saved == LYRIC_GUARD_ENTERING) return;
    if (saved) tl_shadowed--;
    tl_guard = (lyric_guard_rec*)saved;
}

/* Once no record is left, nothing tracks locks, and a table that overflowed inside one must not make later
 * calls on this thread unrecoverable. */
static void lyric_guard_reset_if_idle(void) {
    if (!tl_guard && !tl_shadowed) {
        tl_held_n = 0;
        tl_held_overflow = 0;
    }
}

#if !defined(_WIN32)
/* Drops every record, leaving the thread as it was before the first `try`. */
static void lyric_guard_forget(void) {
    tl_guard = NULL;
    tl_guard_entering = 0;
    tl_caught = NULL;
    tl_shadowed = 0;
    tl_held_n = 0;
    tl_held_overflow = 0;
}
#endif

/* No local needs `volatile`: after the longjmp this function reads only `rec` (never modified once
 * `setjmp` returned 0) and thread-local state, and returns. */
int32_t lyric_guarded_call(void* (*start)(void*), void* arg) {
    lyric_guard_rec rec;
    rec.prev = tl_guard;
    rec.held_mark = tl_held_n;
    rec.from_try = 0;
    rec.message = NULL;
    if (setjmp(rec.env) == 0) {
        tl_guard = &rec;
        tl_guard_entering = 1;
        start(arg);
        tl_guard_entering = 0;
        tl_guard = rec.prev;
        lyric_guard_reset_if_idle();
        return 0;
    }
    return 1;
}

void* lyric_try_enter(void) {
    lyric_guard_rec* rec = (lyric_guard_rec*)lyric_alloc(sizeof *rec);
    rec->prev = tl_guard;
    rec->held_mark = tl_held_n;
    rec->from_try = 1;
    rec->message = NULL;
    tl_guard = rec;
    return &rec->env;
}

void lyric_try_exit(void) {
    lyric_guard_rec* rec = tl_guard;
    if (!rec || !rec->from_try) {
        lyric_panic_abort("lyric_try_exit with no active try", __FILE__, __LINE__);
    }
    tl_guard = rec->prev;
    lyric_free(rec);
    lyric_guard_reset_if_idle();
}

LyricString* lyric_try_caught(void) {
    lyric_guard_rec* rec = tl_caught;
    if (!rec) {
        lyric_panic_abort("lyric_try_caught with no recovered panic", __FILE__, __LINE__);
    }
    tl_caught = NULL;
    const char* text = rec->message ? rec->message : "";
    LyricString* s = lyric_string_from_literal((const uint8_t*)text, (int64_t)strlen(text));
    free(rec->message);
    lyric_free(rec);
    lyric_guard_reset_if_idle();
    return s;
}

void* lyric_try_take(void) {
    lyric_guard_rec* rec = tl_caught;
    if (!rec) {
        lyric_panic_abort("lyric_try_take with no recovered panic", __FILE__, __LINE__);
    }
    tl_caught = NULL;
    lyric_guard_reset_if_idle();
    return rec;
}

_Noreturn void lyric_try_rethrow(void* held) {
    lyric_guard_rec* rec = (lyric_guard_rec*)held;
    free(tl_rethrown);
    tl_rethrown = rec->message;
    const char* file = rec->file;
    int32_t line = rec->line;
    lyric_free(rec);
    lyric_panic_msg(tl_rethrown ? tl_rethrown : "", file, line);
}

LyricString* lyric_guarded_message(void) {
    size_t n = strlen(tl_guard_message);
    return lyric_string_from_literal((const uint8_t*)tl_guard_message, (int64_t)n);
}

/* Ends the innermost guarded call with this panic.  Returns only when there is
 * nothing to recover to. */
static void lyric_guard_recover(const char* msg, const char* file, int32_t line) {
    lyric_guard_rec* rec = tl_guard;
    if (!rec) return;
    if (tl_held_overflow) {
        /* More locks than the table tracks: abandoning the frames could leave
         * one locked for good, so this panic is fatal. */
        fprintf(stderr, "lyric: a panic inside a guarded call is not recoverable: more than %d locks were taken inside it\n",
                LYRIC_GUARD_HELD_MAX);
        return;
    }
    snprintf(tl_guard_message, sizeof tl_guard_message, "%s (%s:%d)", msg ? msg : "", file ? file : "<unknown>", (int)line);
    tl_guard_entering = 0; /* a start that panicked before its trampoline entered leaves no stale handshake */
    tl_guard = NULL; /* a failure while releasing must abort, not recover */
    while (tl_held_n > rec->held_mark) {
        lyric_guard_held h = tl_held[--tl_held_n];
        if (h.m) lyric_mutex_unlock(h.m);
        else lyric_gate_unlock();
    }
    tl_guard = rec->prev;
    if (rec->from_try) {
        const char* text = msg ? msg : "";
        size_t n = strlen(text) + 1;
        rec->message = (char*)malloc(n);
        if (rec->message) memcpy(rec->message, text, n);
        rec->file = file;
        rec->line = line;
        tl_caught = rec;
#if !defined(_WIN32)
        /* The compiled frame saved no signal mask (`_setjmp`), so none is restored. */
        _longjmp(rec->env, 1);
#endif
    }
    longjmp(rec->env, 1);
}
#else
int32_t lyric_guarded_call(void* (*start)(void*), void* arg) {
    start(arg);
    return 0;
}

LyricString* lyric_guarded_message(void) {
    return lyric_string_from_literal((const uint8_t*)"", 0);
}

void* lyric_guard_shadow_enter(void) { return NULL; }
void lyric_guard_shadow_leave(void* saved) { (void)saved; }
void lyric_guard_note_lock(void* m) { (void)m; }
void lyric_guard_note_unlock(void* m) { (void)m; }
void lyric_guard_note_gate_lock(void) {}
void lyric_guard_note_gate_unlock(void) {}
static void lyric_guard_recover(const char* msg, const char* file, int32_t line) {
    (void)msg;
    (void)file;
    (void)line;
}
#endif

_Noreturn void lyric_panic_abort(const char* msg, const char* file, int32_t line) {
#if !defined(_WIN32) && !defined(__wasi__)
    int trap_fd = lyric_panic_trap_fd;
    if (trap_fd >= 0) lyric_panic_trap_report(trap_fd, msg);
#endif
    fprintf(stderr, "lyric panic at %s:%d: %s\n",
            file ? file : "<unknown>", line, msg ? msg : "");
    fflush(stderr);
    abort();
}

_Noreturn void lyric_panic_msg(const char* msg, const char* file, int32_t line) {
    lyric_guard_recover(msg, file, line);
    lyric_panic_abort(msg, file, line);
}

/* ── IEEE 754 bit patterns (Std.Math floatToBits & co.) ────────────── */

/* memcpy, not a union or pointer cast: the only bit reinterpretation C
 * defines.  Every bit is kept, NaN payloads included, as .NET's
 * BitConverter and the JVM's raw-bits methods do. */
int32_t lyric_float_to_bits(float x) {
    int32_t bits;
    memcpy(&bits, &x, sizeof bits);
    return bits;
}

float lyric_float_from_bits(int32_t bits) {
    float x;
    memcpy(&x, &bits, sizeof x);
    return x;
}

int64_t lyric_double_to_bits(double x) {
    int64_t bits;
    memcpy(&bits, &x, sizeof bits);
    return bits;
}

double lyric_double_from_bits(int64_t bits) {
    double x;
    memcpy(&x, &bits, sizeof x);
    return x;
}
