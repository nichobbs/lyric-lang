/* lyric_process.c — subprocess execution with full stdout/stderr
 * capture for Std.Process (native/plan/07-stdlib-port.md).
 *
 * Always fork + execvp directly on the caller's path: no shell is ever
 * invoked, so there is no argument interpolation to worry about. argv
 * is built in the parent (malloc after fork but before exec is unsafe
 * in a multi-threaded process); the child only performs
 * async-signal-safe calls (dup2/close/execvp/_exit) between fork and
 * exec.
 */
#if defined(__linux__)
/* _GNU_SOURCE for pipe2 (O_CLOEXEC pipe creation without a race). */
#define _GNU_SOURCE
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
#endif

#include "lyric_rt.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

/* Both capture pipes are created CLOEXEC: without the flag, a fork raced
 * by another thread (or any other subprocess spawned while this capture
 * is in flight) inherits the write ends across its own exec, holding the
 * read loop open past this child's exit.  Linux pipe2 sets the flag
 * atomically; elsewhere pipe + fcntl is the best available. */
static int pipe_cloexec(int fds[2]) {
#if defined(__linux__)
    return pipe2(fds, O_CLOEXEC);
#else
    if (pipe(fds) != 0) return -1;
    if (fcntl(fds[0], F_SETFD, FD_CLOEXEC) < 0 ||
        fcntl(fds[1], F_SETFD, FD_CLOEXEC) < 0) {
        close(fds[0]);
        close(fds[1]);
        return -1;
    }
    return 0;
#endif
}

/* Growable byte buffer used to accumulate one pipe's captured output. */
typedef struct {
    uint8_t* data;
    int64_t len;
    int64_t cap;
} ProcBuf;

static void procbuf_append(ProcBuf* b, const uint8_t* chunk, int64_t n) {
    if (b->len + n > b->cap) {
        int64_t newcap = b->cap < 4096 ? 4096 : b->cap;
        while (newcap < b->len + n) {
            if (newcap > INT64_MAX / 2) /* doubling would overflow (UB) */
                lyric_panic_msg("process output exceeds capacity", "lyric_process.c", __LINE__);
            newcap *= 2;
        }
        uint8_t* nd = (uint8_t*)realloc(b->data, (size_t)newcap);
        if (!nd) lyric_panic_msg("OOM capturing process output", "lyric_process.c", __LINE__);
        b->data = nd;
        b->cap = newcap;
    }
    memcpy(b->data + b->len, chunk, (size_t)n);
    b->len += n;
}

/* errno of the most recent failed start on this thread, for
 * lyric_process_run_inherited and lyric_process_piped_spawn (0 when the
 * cause is unknown). */
static _Thread_local int32_t last_spawn_errno = 0;

/* Child-side only (between fork and exec, async-signal-safe calls only):
 * report a failure that happened before exec through the spawn's
 * exec-failure pipe, with the errno that caused it, then _exit(126).  The
 * parent reads those bytes exactly as it reads an execvp failure and reports
 * a spawn failure.  A bare _exit(126) would only close the pipe, which the
 * parent reads as EOF -- the success signal -- and hand back a handle to a
 * child that is already dead. */
static void child_fail(int report_fd) {
    int e = errno != 0 ? errno : EIO;
    ssize_t wr;
    do {
        wr = write(report_fd, &e, sizeof e);
    } while (wr < 0 && errno == EINTR);
    _exit(126);
}

/* Shared fork/exec: spawn `path` with `args`, wiring fresh capture pipes
 * to the child's stdin/stdout/stderr.  stdin is ALWAYS piped — matching
 * the managed twin, which always redirects it: the parent writes the
 * (possibly empty) content and closes, so the child reads EOF instead
 * of inheriting the parent's terminal.  On success returns the child
 * pid and stores the parent-side ends (stdout/stderr READ, stdin
 * WRITE); on failure returns -1 with nothing open.  A failed exec (no such
 * program, not executable) is a spawn failure, not exit code 127, as on
 * the managed twins whose Process.Start throws: the child writes errno to a
 * CLOEXEC pipe only if execvp returns, so the parent reads EOF on success
 * and 4 bytes on failure. */
static pid_t spawn_capture(const char* path, LyricList* args, int* out_rd, int* err_rd, int* in_wr) {
    int out_pipe[2];
    int err_pipe[2];
    int in_pipe[2];
    if (pipe_cloexec(out_pipe) != 0) return -1;
    if (pipe_cloexec(err_pipe) != 0) {
        close(out_pipe[0]);
        close(out_pipe[1]);
        return -1;
    }
    if (pipe_cloexec(in_pipe) != 0) {
        close(out_pipe[0]);
        close(out_pipe[1]);
        close(err_pipe[0]);
        close(err_pipe[1]);
        return -1;
    }
    int exec_pipe[2];
    if (pipe_cloexec(exec_pipe) != 0) {
        close(out_pipe[0]);
        close(out_pipe[1]);
        close(err_pipe[0]);
        close(err_pipe[1]);
        close(in_pipe[0]);
        close(in_pipe[1]);
        return -1;
    }
    /* If the parent had fds 0-2 closed, the write end could be one of them and
     * the child's dup2 onto 0/1/2 would overwrite it, losing the exec report:
     * lift it to >= 3 (still close-on-exec). */
    if (exec_pipe[1] < 3) {
        int lifted = fcntl(exec_pipe[1], F_DUPFD_CLOEXEC, 3);
        if (lifted < 0) {
            close(out_pipe[0]);
            close(out_pipe[1]);
            close(err_pipe[0]);
            close(err_pipe[1]);
            close(in_pipe[0]);
            close(in_pipe[1]);
            close(exec_pipe[0]);
            close(exec_pipe[1]);
            return -1;
        }
        close(exec_pipe[1]);
        exec_pipe[1] = lifted;
    }
#if defined(__APPLE__)
    /* Writes to the stdin pipe after the child exits must not raise
     * SIGPIPE; macOS has a per-fd opt-out (Linux handles it around each
     * write in stdin_write instead — see there).  stdin_write's macOS
     * arm relies on this flag being set, so a failure here would turn a
     * routine child-exits-early EPIPE into process death — treat it as
     * the invariant violation it is, like set_nonblock (#5110, #5172). */
    if (fcntl(in_pipe[1], F_SETNOSIGPIPE, 1) < 0) {
        lyric_panic_msg("cannot set F_SETNOSIGPIPE on the stdin pipe", "lyric_process.c", __LINE__);
    }
#endif

    int64_t nargs = args ? lyric_list_len(args) : 0;
    char** argv = (char**)malloc((size_t)(nargs + 2) * sizeof(char*));
    if (!argv) {
        close(out_pipe[0]);
        close(out_pipe[1]);
        close(err_pipe[0]);
        close(err_pipe[1]);
        close(in_pipe[0]);
        close(in_pipe[1]);
        close(exec_pipe[0]);
        close(exec_pipe[1]);
        return -1;
    }
    argv[0] = (char*)path; /* borrowed: never freed below */
    for (int64_t i = 0; i < nargs; i++) {
        LyricString* s = (LyricString*)(intptr_t)lyric_list_get(args, i);
        argv[i + 1] = (char*)lyric_string_to_cstring(s);
    }
    argv[nargs + 1] = NULL;

    pid_t pid = fork();
    if (pid < 0) {
        for (int64_t i = 0; i < nargs; i++) lyric_cstring_free(argv[i + 1]);
        free(argv);
        close(exec_pipe[0]);
        close(exec_pipe[1]);
        close(out_pipe[0]);
        close(out_pipe[1]);
        close(err_pipe[0]);
        close(err_pipe[1]);
        close(in_pipe[0]);
        close(in_pipe[1]);
        return -1;
    }

    if (pid == 0) {
        /* Child: own process group first, then wire the pipes onto fds
         * 0/1/2 and exec.  Only async-signal-safe calls from here to
         * exec (or _exit).
         *
         * The new group is what lets a deadline kill take the child's
         * whole descendant tree with one kill(-pid) — the managed
         * twin's Kill(entireProcessTree: true) semantics, without the
         * walk-the-tree races (D-N-025).  A fresh fork child cannot be
         * a session leader, so setpgid(0, 0) cannot legitimately fail
         * -- except on macOS, where it intermittently fails with EPERM
         * while the parent's own setpgid(pid, pid) (below) is in flight
         * (seen at about 1 run in 100 on arm64 CI, #9583).  The parent's
         * call is the same idiom, so the child ignores a failure here; if
         * both ever fail, the kill paths fall back to the direct pid.
         *
         * Trade-off, documented in D-N-025: a group-isolated child no
         * longer receives terminal-generated signals (Ctrl+C) with the
         * parent; parent death still closes the pipes, so the child
         * sees EOF/EPIPE instead.
         *
         * If the parent had any of fds 0/1/2 closed, pipe() may have
         * handed the pipes those very numbers, so a source fd can
         * collide with a dup2 target.  Rather than case-analyse the
         * aliasing (the pre-stdin version of this block did, for two
         * targets), first lift every source above the target range
         * with F_DUPFD: afterwards all sources are >= 3 and the three
         * dup2 calls cannot clobber one another.  dup2 leaves CLOEXEC
         * clear on the target, so 0/1/2 survive the exec; the lifted
         * sources are closed explicitly. */
        (void)setpgid(0, 0);
        close(out_pipe[0]);
        close(err_pipe[0]);
        close(in_pipe[1]);
        int in_src = in_pipe[0];
        int out_src = out_pipe[1];
        int err_src = err_pipe[1];
        if (in_src < 3) {
            in_src = fcntl(in_src, F_DUPFD, 3);
            if (in_src < 0) child_fail(exec_pipe[1]);
            close(in_pipe[0]);
        }
        if (out_src < 3) {
            out_src = fcntl(out_src, F_DUPFD, 3);
            if (out_src < 0) child_fail(exec_pipe[1]);
            close(out_pipe[1]);
        }
        if (err_src < 3) {
            err_src = fcntl(err_src, F_DUPFD, 3);
            if (err_src < 0) child_fail(exec_pipe[1]);
            close(err_pipe[1]);
        }
        if (dup2(in_src, STDIN_FILENO) < 0) child_fail(exec_pipe[1]);
        if (dup2(out_src, STDOUT_FILENO) < 0) child_fail(exec_pipe[1]);
        if (dup2(err_src, STDERR_FILENO) < 0) child_fail(exec_pipe[1]);
        close(in_src);
        close(out_src);
        close(err_src);
        execvp(path, argv);
        int e = errno;
        ssize_t wr;
        do {
            wr = write(exec_pipe[1], &e, sizeof e);
        } while (wr < 0 && errno == EINTR);
        _exit(127); /* execvp failed (e.g. path not found) */
    }

    /* Parent: mirror the child's setpgid so a kill(-pid) issued before
     * the child has run cannot miss the group (the standard double-
     * setpgid idiom).  EACCES just means the child already exec'd —
     * its own setpgid ran first — so the result is ignored. */
    (void)setpgid(pid, pid);
    /* Close the child-side ends and the argv cstrings (fork already
     * gave the child its own copy-on-write copy of both). */
    close(out_pipe[1]);
    close(err_pipe[1]);
    close(in_pipe[0]);
    close(exec_pipe[1]);
    for (int64_t i = 0; i < nargs; i++) lyric_cstring_free(argv[i + 1]);
    free(argv);
    /* EOF here means the exec succeeded (the CLOEXEC write end closed);
     * 4 bytes mean it failed with that errno. */
    int child_errno = 0;
    ssize_t got;
    do {
        got = read(exec_pipe[0], &child_errno, sizeof child_errno);
    } while (got < 0 && errno == EINTR);
    close(exec_pipe[0]);
    if (got == (ssize_t)sizeof child_errno) {
        int status = 0;
        pid_t w;
        do {
            w = waitpid(pid, &status, 0);
        } while (w < 0 && errno == EINTR);
        close(out_pipe[0]);
        close(err_pipe[0]);
        close(in_pipe[1]);
        last_spawn_errno = child_errno;
        return -1;
    }
    /* Success path ONLY: every failure path above returns -1 before
     * reaching these writes, so callers' -1 sentinels survive a failed
     * spawn and their close/free paths stay no-ops. */
    *out_rd = out_pipe[0];
    *err_rd = err_pipe[0];
    *in_wr = in_pipe[1];
    return pid;
}

/* Write to the child's stdin pipe without the process dying on
 * SIGPIPE when the child has already closed its end (or exited): on
 * macOS the fd carries F_SETNOSIGPIPE (set at creation); on Linux the
 * signal is blocked for the duration and a SIGPIPE our own write
 * generated is consumed before unblocking (skipped when the caller
 * already had it blocked — then it stays pending for them).  Returns
 * the write(2) result with errno preserved (EPIPE = child gone). */
static ssize_t stdin_write(int fd, const uint8_t* data, size_t len) {
#if defined(__APPLE__)
    return write(fd, data, len);
#else
    sigset_t pipe_set;
    sigset_t old_set;
    sigemptyset(&pipe_set);
    sigaddset(&pipe_set, SIGPIPE);
    /* Like the fcntl invariant checks above (#5110, #5172): a silent
     * pthread_sigmask failure would let a dead child's EPIPE arrive as
     * a process-killing SIGPIPE — the exact failure this helper
     * exists to prevent — so treat it as unrecoverable (#5178). */
    if (pthread_sigmask(SIG_BLOCK, &pipe_set, &old_set) != 0) {
        lyric_panic_msg("cannot block SIGPIPE around a stdin write", "lyric_process.c", __LINE__);
    }
    ssize_t n = write(fd, data, len);
    int saved = errno;
    if (n < 0 && saved == EPIPE && !sigismember(&old_set, SIGPIPE)) {
        struct timespec zero = {0, 0};
        sigtimedwait(&pipe_set, NULL, &zero);
    }
    if (pthread_sigmask(SIG_SETMASK, &old_set, NULL) != 0) {
        lyric_panic_msg("cannot restore the signal mask after a stdin write", "lyric_process.c", __LINE__);
    }
    errno = saved;
    return n;
#endif
}

/* A blocking read end would let pump_fd stall the whole scheduler
 * thread; on a fresh pipe fd fcntl cannot realistically fail, so treat
 * failure as the invariant violation it is rather than degrading to
 * blocking reads silently (#5110). */
static void set_nonblock(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) < 0) {
        lyric_panic_msg("cannot make a capture pipe nonblocking", "lyric_process.c", __LINE__);
    }
}

/* Blocking capture with stdin content and a kill-on-deadline timeout
 * (#4752).  stdin writes interleave with stdout/stderr reads in one
 * poll loop, so a child that fills an output pipe while the parent is
 * mid-write cannot deadlock either side.  timeout_ms < 0 means no
 * timeout; on expiry the child's whole process group is SIGKILLed
 * (D-N-025), already-captured output is preserved, and *out_timed_out
 * reports 1 UNLESS the reap shows the child had already exited
 * normally (the same #5107 contract as the async op's kill). */
int32_t lyric_process_run(const char* path, LyricList* args,
                           LyricString* stdin_content, int32_t timeout_ms,
                           int32_t* out_exit_code,
                           LyricString** out_stdout,
                           LyricString** out_stderr,
                           int32_t* out_timed_out) {
    int out_rd = -1;
    int err_rd = -1;
    int in_wr = -1;
    pid_t pid = spawn_capture(path, args, &out_rd, &err_rd, &in_wr);
    if (pid < 0) return -1;

    const uint8_t* in_data = stdin_content ? LYRIC_STRING_DATA(stdin_content) : NULL;
    int64_t in_len = stdin_content ? lyric_string_len(stdin_content) : 0;
    int64_t in_off = 0;
    if (in_len == 0) {
        close(in_wr);
        in_wr = -1;
    } else {
        /* POSIX: a blocking pipe write of more than PIPE_BUF bytes blocks
         * until the FULL count is written, so one large stdin_write here
         * would deadlock against the child's full stdout pipe.  Nonblocking
         * partial writes keep the poll loop interleaving writes and reads. */
        set_nonblock(in_wr);
    }

    int64_t deadline_ns = timeout_ms >= 0 ? lyric_monotonic_nanos() + (int64_t)timeout_ms * 1000000 : -1;
    int killed = 0;
    int64_t kill_ns = 0;
    int timed_out = 0;

    ProcBuf outbuf;
    outbuf.data = NULL;
    outbuf.len = 0;
    outbuf.cap = 0;
    ProcBuf errbuf;
    errbuf.data = NULL;
    errbuf.len = 0;
    errbuf.cap = 0;

    struct pollfd fds[3];
    fds[0].fd = out_rd;
    fds[0].events = POLLIN;
    fds[1].fd = err_rd;
    fds[1].events = POLLIN;
    fds[2].fd = in_wr;
    fds[2].events = POLLOUT;

    uint8_t chunk[4096];
    while (fds[0].fd >= 0 || fds[1].fd >= 0) {
        /* Before the deadline: wait until it.  After a kill: 100 ms
         * waits under a 2 s total drain budget, so a grandchild holding
         * an inherited pipe write end past the (dead) child cannot
         * stall the EOF wait — whether it sits idle (one empty window
         * ends the drain) or keeps writing (the budget does, #5176).
         * Either way the drain gives up and force-closes below. */
        int wait_ms = -1;
        if (killed) {
            if (lyric_monotonic_nanos() - kill_ns > 2000000000LL) {
                break; /* post-kill drain budget exhausted; force-close below */
            }
            wait_ms = 100;
        } else if (deadline_ns >= 0) {
            int64_t left_ns = deadline_ns - lyric_monotonic_nanos();
            if (left_ns <= 0) {
                wait_ms = 0;
            } else {
                /* Clamp: a timeout_ms near INT32_MAX yields more
                 * milliseconds than poll()'s int timeout holds (#5174);
                 * at the cap poll simply wakes and re-arms. */
                int64_t left_ms = left_ns / 1000000 + 1;
                wait_ms = left_ms > INT32_MAX ? INT32_MAX : (int)left_ms;
            }
        }
        int ready = poll(fds, 3, wait_ms);
        if (ready < 0) {
            if (errno == EINTR) continue;
            break; /* give up capturing; still reap the child below */
        }
        if (ready == 0) {
            if (killed) {
                break; /* post-kill drain exhausted; force-close below */
            }
            /* Deadline expired: kill the child's whole process group
             * (D-N-025 — spawn_capture put it in its own), stop
             * feeding stdin, and keep draining until the output pipes
             * report EOF.  The direct-pid fallback covers the
             * cannot-happen case of both setpgid calls failing. */
            if (kill(-pid, SIGKILL) != 0) {
                kill(pid, SIGKILL);
            }
            killed = 1;
            kill_ns = lyric_monotonic_nanos();
            if (fds[2].fd >= 0) {
                close(fds[2].fd);
                fds[2].fd = -1;
            }
            continue;
        }
        for (int i = 0; i < 2; i++) {
            if (fds[i].fd < 0 || fds[i].revents == 0) continue;
            ssize_t n = read(fds[i].fd, chunk, sizeof chunk);
            if (n > 0) {
                procbuf_append(i == 0 ? &outbuf : &errbuf, chunk, n);
            } else if (n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN)) {
                close(fds[i].fd);
                fds[i].fd = -1;
            }
        }
        if (fds[2].fd >= 0 && fds[2].revents != 0) {
            /* POLLERR without POLLOUT = the child closed its stdin;
             * remaining content is silently dropped, matching the
             * managed twin (its writer throw is absorbed). */
            if ((fds[2].revents & POLLOUT) != 0) {
                ssize_t n = stdin_write(fds[2].fd, in_data + in_off, (size_t)(in_len - in_off));
                if (n > 0) {
                    in_off += n;
                } else if (n < 0 && errno != EINTR && errno != EAGAIN) {
                    in_off = in_len; /* EPIPE or hard error: drop the rest */
                }
            } else {
                in_off = in_len;
            }
            if (in_off >= in_len) {
                close(fds[2].fd);
                fds[2].fd = -1;
            }
        }
    }
    if (fds[0].fd >= 0) close(fds[0].fd);
    if (fds[1].fd >= 0) close(fds[1].fd);
    if (fds[2].fd >= 0) close(fds[2].fd);

    int status = 0;
    pid_t w;
    do {
        w = waitpid(pid, &status, 0);
    } while (w < 0 && errno == EINTR);

    if (w < 0) {
        free(outbuf.data);
        free(errbuf.data);
        return -1;
    }
    if (killed) {
        /* #5107 contract: a child that exited normally before the kill
         * landed is not a timeout — its real status was reaped. */
        timed_out = WIFSIGNALED(status) ? 1 : 0;
    }

    int32_t exit_code;
    if (WIFEXITED(status)) {
        exit_code = WEXITSTATUS(status);
    } else if (WIFSIGNALED(status)) {
        exit_code = 128 + WTERMSIG(status);
    } else {
        exit_code = -1;
    }

    *out_exit_code = exit_code;
    *out_stdout = lyric_string_from_literal(outbuf.data, outbuf.len);
    *out_stderr = lyric_string_from_literal(errbuf.data, errbuf.len);
    if (out_timed_out) *out_timed_out = timed_out;
    free(outbuf.data);
    free(errbuf.data);
    return 0;
}

/* Inherited-stdio run for Std.Process.run: the child shares the caller's
 * stdin/stdout/stderr and process group (terminal signals reach both,
 * unlike the captured runs above, which isolate the child in its own
 * group for deadline kills).
 *
 * A failed exec is reported back as a spawn failure rather than as exit
 * code 127, matching the managed twins, whose Process.Start throws when
 * the executable cannot be started: the child writes errno to a CLOEXEC
 * pipe only if execvp returns, so the parent reads EOF on success and 4
 * bytes on failure. */
int32_t lyric_process_last_spawn_errno(void) {
    return last_spawn_errno;
}

/* strerror's text for `e`, copied under a lock: strerror's buffer is not
 * guaranteed thread-safe, and strerror_r's signature differs between the
 * XSI and GNU variants. */
LyricString* lyric_process_errno_message(int32_t e) {
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&lock);
    const char* m = strerror((int)e);
    LyricString* out = lyric_string_from_literal((const uint8_t*)m, (int64_t)strlen(m));
    pthread_mutex_unlock(&lock);
    return out;
}

static int32_t status_to_exit_code(int status);

int32_t lyric_process_run_inherited(const char* path, LyricList* args,
                                    int32_t* out_exit_code) {
    int errpipe[2];
    if (pipe_cloexec(errpipe) != 0) {
        last_spawn_errno = errno;
        return -1;
    }

    int64_t nargs = args ? lyric_list_len(args) : 0;
    char** argv = (char**)malloc((size_t)(nargs + 2) * sizeof(char*));
    if (!argv) {
        close(errpipe[0]);
        close(errpipe[1]);
        last_spawn_errno = ENOMEM;
        return -1;
    }
    argv[0] = (char*)path; /* borrowed: never freed below */
    for (int64_t i = 0; i < nargs; i++) {
        LyricString* s = (LyricString*)(intptr_t)lyric_list_get(args, i);
        argv[i + 1] = (char*)lyric_string_to_cstring(s);
    }
    argv[nargs + 1] = NULL;

    pid_t pid = fork();
    int fork_errno = errno;
    if (pid == 0) {
        /* Child: only async-signal-safe calls until exec or _exit. */
        close(errpipe[0]);
        execvp(path, argv);
        int e = errno;
        ssize_t wr;
        do {
            wr = write(errpipe[1], &e, sizeof e);
        } while (wr < 0 && errno == EINTR);
        _exit(127);
    }

    for (int64_t i = 0; i < nargs; i++) lyric_cstring_free(argv[i + 1]);
    free(argv);
    close(errpipe[1]);
    if (pid < 0) {
        close(errpipe[0]);
        last_spawn_errno = fork_errno;
        return -1;
    }

    int child_errno = 0;
    ssize_t n;
    do {
        n = read(errpipe[0], &child_errno, sizeof child_errno);
    } while (n < 0 && errno == EINTR);
    close(errpipe[0]);

    int status = 0;
    pid_t w;
    do {
        w = waitpid(pid, &status, 0);
    } while (w < 0 && errno == EINTR);
    if (w < 0) {
        last_spawn_errno = errno;
        return -1;
    }
    if (n == (ssize_t)sizeof child_errno) { /* exec failed */
        last_spawn_errno = child_errno;
        return -1;
    }

    *out_exit_code = status_to_exit_code(status);
    return 0;
}

/* ── Nonblocking capture op (the async process leaf, D-N-023) ─────────
 *
 * The cooperative scheduler cannot block in lyric_process_run: a
 * coroutine that captures a subprocess instead drives this op through
 * repeated nonblocking pumps, parking itself between pumps via the
 * async sleep leaf (the same 1 ms poll cadence the JVM kernel twin
 * documents for its drain loop).  The op is a raw malloc'd handle —
 * Lyric holds it as NativePtr[Byte] and frees it explicitly. */
typedef struct LyricProcOp {
    pid_t pid;
    int out_fd; /* -1 once EOF */
    int err_fd;
    int in_fd; /* stdin write end; -1 once fully written (or dropped) */
    ProcBuf outbuf;
    ProcBuf errbuf;
    uint8_t* stdin_data; /* owned copy — the caller's string may die first */
    int64_t stdin_len;
    int64_t stdin_off;
    int32_t spawn_failed;
    int32_t done; /* pipes drained AND child reaped */
    int32_t exit_code;
} LyricProcOp;

void* lyric_process_start(const char* path, LyricList* args, LyricString* stdin_content) {
    LyricProcOp* op = (LyricProcOp*)calloc(1, sizeof(LyricProcOp));
    if (!op) lyric_panic_msg("OOM starting process op", "lyric_process.c", __LINE__);
    op->out_fd = -1;
    op->err_fd = -1;
    op->in_fd = -1;
    op->exit_code = -1;
    int64_t in_len = stdin_content ? lyric_string_len(stdin_content) : 0;
    if (in_len > 0) {
        op->stdin_data = (uint8_t*)malloc((size_t)in_len);
        if (!op->stdin_data) lyric_panic_msg("OOM copying process stdin", "lyric_process.c", __LINE__);
        memcpy(op->stdin_data, LYRIC_STRING_DATA(stdin_content), (size_t)in_len);
        op->stdin_len = in_len;
    }
    pid_t pid = spawn_capture(path, args, &op->out_fd, &op->err_fd, &op->in_fd);
    if (pid < 0) {
        op->spawn_failed = 1;
        op->done = 1;
        return op;
    }
    op->pid = pid;
    set_nonblock(op->out_fd);
    set_nonblock(op->err_fd);
    if (op->stdin_len == 0) {
        close(op->in_fd);
        op->in_fd = -1;
    } else {
        set_nonblock(op->in_fd);
    }
    return op;
}

int32_t lyric_process_spawn_failed(void* raw) {
    return ((LyricProcOp*)raw)->spawn_failed;
}

/* Drain whatever is available from one pipe without blocking; closes
 * the fd (and marks it -1) on EOF or a hard error. */
static void pump_fd(int* fd, ProcBuf* buf) {
    if (*fd < 0) return;
    uint8_t chunk[4096];
    for (;;) {
        ssize_t n = read(*fd, chunk, sizeof chunk);
        if (n > 0) {
            procbuf_append(buf, chunk, n);
            continue;
        }
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return;
        if (n < 0 && errno == EINTR) continue;
        close(*fd); /* EOF or hard error */
        *fd = -1;
        return;
    }
}

static int32_t status_to_exit_code(int status) {
    if (WIFEXITED(status)) return WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return 128 + WTERMSIG(status);
    return -1;
}

/* One nonblocking step: flush pending stdin, drain available output;
 * once both output pipes hit EOF, try a WNOHANG reap.  Returns 1 when
 * the op is fully done. */
int32_t lyric_process_pump(void* raw) {
    LyricProcOp* op = (LyricProcOp*)raw;
    if (op->done) return 1;
    while (op->in_fd >= 0) {
        ssize_t n = stdin_write(op->in_fd, op->stdin_data + op->stdin_off, (size_t)(op->stdin_len - op->stdin_off));
        if (n > 0) {
            op->stdin_off += n;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break; /* pipe buffer full; retry next pump */
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            op->stdin_off = op->stdin_len; /* EPIPE or hard error: drop the rest */
        }
        if (op->stdin_off >= op->stdin_len) {
            close(op->in_fd);
            op->in_fd = -1;
        }
    }
    pump_fd(&op->out_fd, &op->outbuf);
    pump_fd(&op->err_fd, &op->errbuf);
    if (op->out_fd < 0 && op->err_fd < 0) {
        int status = 0;
        pid_t w = waitpid(op->pid, &status, WNOHANG);
        if (w == op->pid) {
            op->exit_code = status_to_exit_code(status);
            op->done = 1;
        } else if (w < 0 && errno != EINTR) {
            op->exit_code = -1; /* already reaped elsewhere — should not happen */
            op->done = 1;
        }
    }
    return op->done;
}

/* Timeout path: SIGKILL the child's process group (D-N-025), drain
 * what already arrived, close the pipes, and reap (blocking — the
 * child is dead, the reap is immediate).  After this the op is done.
 * Returns 1 when the kill
 * actually terminated the child; 0 when the child had already exited
 * (a SIGKILL landing on a zombie does not alter its status, so the
 * reap reports the child's REAL exit) — the caller must not report a
 * timeout in that case (#5107: the child can finish inside the window
 * between the last WNOHANG pump and the deadline firing). */
int32_t lyric_process_kill(void* raw) {
    LyricProcOp* op = (LyricProcOp*)raw;
    if (op->done) return 0;
    /* Group kill (D-N-025): takes the child's descendants too; the
     * direct-pid fallback covers the cannot-happen case of both
     * setpgid calls failing. */
    if (kill(-op->pid, SIGKILL) != 0) {
        kill(op->pid, SIGKILL);
    }
    if (op->in_fd >= 0) {
        close(op->in_fd);
        op->in_fd = -1;
    }
    pump_fd(&op->out_fd, &op->outbuf);
    pump_fd(&op->err_fd, &op->errbuf);
    if (op->out_fd >= 0) {
        close(op->out_fd);
        op->out_fd = -1;
    }
    if (op->err_fd >= 0) {
        close(op->err_fd);
        op->err_fd = -1;
    }
    int status = 0;
    pid_t w;
    do {
        w = waitpid(op->pid, &status, 0);
    } while (w < 0 && errno == EINTR);
    op->exit_code = w == op->pid ? status_to_exit_code(status) : -1;
    op->done = 1;
    return w == op->pid && WIFSIGNALED(status) ? 1 : 0;
}

int32_t lyric_process_exit_code(void* raw) {
    return ((LyricProcOp*)raw)->exit_code;
}

LyricString* lyric_process_stdout(void* raw) {
    LyricProcOp* op = (LyricProcOp*)raw;
    return lyric_string_from_literal(op->outbuf.data, op->outbuf.len);
}

LyricString* lyric_process_stderr(void* raw) {
    LyricProcOp* op = (LyricProcOp*)raw;
    return lyric_string_from_literal(op->errbuf.data, op->errbuf.len);
}

void lyric_process_free(void* raw) {
    LyricProcOp* op = (LyricProcOp*)raw;
    if (op->out_fd >= 0) close(op->out_fd);
    if (op->err_fd >= 0) close(op->err_fd);
    if (op->in_fd >= 0) close(op->in_fd);
    free(op->stdin_data);
    free(op->outbuf.data);
    free(op->errbuf.data);
    free(op);
}

/* ── Long-lived piped child stdio (issue #6142) ────────────────────────
 *
 * A different shape from both spawn_capture (batch: pipe stdout+stderr,
 * drain to completion, then reap) and its async twin (same, nonblocking):
 * this is a HELD handle a caller writes/reads on repeatedly for the
 * child's whole lifetime, exactly matching the dotnet
 * (`RedirectStandardInput`/`RedirectStandardOutput` only) and JVM
 * (`Redirect.INHERIT` on stderr) kernel twins' documented contract
 * (docs/62 §5.2; _kernel/process_piped_host.l's own module header) —
 * only stdin and stdout are piped; stderr is left inherited from this
 * process. A piped child that also had its stderr captured but never
 * drained would risk blocking on a full OS pipe buffer the moment it
 * logged enough output -- exactly the failure mode leaving stderr
 * inherited avoids, and the entire reason this is a SEPARATE spawn
 * helper rather than a 2-pipe call to spawn_capture. */

/* Spawn `path` with `args`, wiring fresh pipes to ONLY the child's stdin
 * and stdout (fd 2 / stderr is left completely untouched, so it stays
 * inherited from this process). On success returns the child pid and
 * stores the parent-side stdout READ end and stdin WRITE end; on
 * failure returns -1 with nothing left open. Mirrors spawn_capture's
 * fork/exec structure and its low-fd aliasing guard, minus the third
 * (stderr) pipe. */
static pid_t spawn_piped(const char* path, LyricList* args, int* out_rd, int* in_wr) {
    int out_pipe[2];
    int in_pipe[2];
    if (pipe_cloexec(out_pipe) != 0) {
        last_spawn_errno = errno;
        return -1;
    }
    if (pipe_cloexec(in_pipe) != 0) {
        last_spawn_errno = errno;
        close(out_pipe[0]);
        close(out_pipe[1]);
        return -1;
    }
    /* Exec-failure report channel: the child writes errno here only if
     * execvp returns, so the parent reads EOF on success and can report a
     * missing executable as a spawn failure, as the managed twins do
     * (Process.Start / ProcessBuilder.start throw). */
    int err_pipe[2];
    if (pipe_cloexec(err_pipe) != 0) {
        last_spawn_errno = errno;
        close(out_pipe[0]);
        close(out_pipe[1]);
        close(in_pipe[0]);
        close(in_pipe[1]);
        return -1;
    }
#if defined(__APPLE__)
    /* See spawn_capture's identical guard: stdin_write's macOS arm
     * relies on this flag being set on every piped stdin write end. */
    if (fcntl(in_pipe[1], F_SETNOSIGPIPE, 1) < 0) {
        lyric_panic_msg("cannot set F_SETNOSIGPIPE on the stdin pipe", "lyric_process.c", __LINE__);
    }
#endif

    int64_t nargs = args ? lyric_list_len(args) : 0;
    char** argv = (char**)malloc((size_t)(nargs + 2) * sizeof(char*));
    if (!argv) {
        last_spawn_errno = ENOMEM;
        close(out_pipe[0]);
        close(out_pipe[1]);
        close(in_pipe[0]);
        close(in_pipe[1]);
        close(err_pipe[0]);
        close(err_pipe[1]);
        return -1;
    }
    argv[0] = (char*)path; /* borrowed: never freed below */
    for (int64_t i = 0; i < nargs; i++) {
        LyricString* s = (LyricString*)(intptr_t)lyric_list_get(args, i);
        argv[i + 1] = (char*)lyric_string_to_cstring(s);
    }
    argv[nargs + 1] = NULL;

    pid_t pid = fork();
    if (pid < 0) {
        last_spawn_errno = errno;
        for (int64_t i = 0; i < nargs; i++) lyric_cstring_free(argv[i + 1]);
        free(argv);
        close(out_pipe[0]);
        close(out_pipe[1]);
        close(in_pipe[0]);
        close(in_pipe[1]);
        close(err_pipe[0]);
        close(err_pipe[1]);
        return -1;
    }

    if (pid == 0) {
        /* Child: own process group first (D-N-025 -- same
         * kill-the-whole-tree rationale as spawn_capture), then wire
         * stdin/stdout only and exec. Only async-signal-safe calls from
         * here to exec (or _exit). Lift any source fd that collides
         * with a dup2 TARGET (0/1) above the target range first -- the
         * same guard spawn_capture documents at length -- so the two
         * dup2 calls below cannot clobber one another. */
        (void)setpgid(0, 0); /* see spawn_capture: EPERM races the parent's call on macOS */
        close(out_pipe[0]);
        close(in_pipe[1]);
        close(err_pipe[0]);
        int err_wr = err_pipe[1];
        if (err_wr < 3) {
            err_wr = fcntl(err_wr, F_DUPFD_CLOEXEC, 3);
            if (err_wr < 0) child_fail(err_pipe[1]);
            close(err_pipe[1]);
        }
        int in_src = in_pipe[0];
        int out_src = out_pipe[1];
        if (in_src < 3) {
            in_src = fcntl(in_src, F_DUPFD, 3);
            if (in_src < 0) child_fail(err_wr);
            close(in_pipe[0]);
        }
        if (out_src < 3) {
            out_src = fcntl(out_src, F_DUPFD, 3);
            if (out_src < 0) child_fail(err_wr);
            close(out_pipe[1]);
        }
        if (dup2(in_src, STDIN_FILENO) < 0) child_fail(err_wr);
        if (dup2(out_src, STDOUT_FILENO) < 0) child_fail(err_wr);
        close(in_src);
        close(out_src);
        execvp(path, argv);
        int e = errno;
        ssize_t wr;
        do {
            wr = write(err_wr, &e, sizeof e);
        } while (wr < 0 && errno == EINTR);
        _exit(127);
    }

    /* Parent: mirror the child's setpgid (see spawn_capture's identical
     * comment) and close the child-side ends. */
    (void)setpgid(pid, pid);
    close(out_pipe[1]);
    close(in_pipe[0]);
    close(err_pipe[1]);
    for (int64_t i = 0; i < nargs; i++) lyric_cstring_free(argv[i + 1]);
    free(argv);
    int child_errno = 0;
    ssize_t n;
    do {
        n = read(err_pipe[0], &child_errno, sizeof child_errno);
    } while (n < 0 && errno == EINTR);
    close(err_pipe[0]);
    if (n == (ssize_t)sizeof child_errno) {
        /* exec failed: reap the child and report a spawn failure. */
        last_spawn_errno = child_errno;
        close(out_pipe[0]);
        close(in_pipe[1]);
        int status;
        pid_t w;
        do {
            w = waitpid(pid, &status, 0);
        } while (w < 0 && errno == EINTR);
        return -1;
    }
    *out_rd = out_pipe[0];
    *in_wr = in_pipe[1];
    return pid;
}

/* The held handle itself. Both pipe fds are left BLOCKING (unlike
 * spawn_capture's poll-multiplexed nonblocking pipes): a caller holds
 * this handle across many separate top-level calls with no single loop
 * driving both directions at once, so a plain blocking read/write per
 * call -- the same model Std.TcpHost's hostRead/hostWrite already use
 * for a connection -- is the natural fit, not a nonblocking pump. */
typedef struct LyricPipedProc {
    pid_t pid;
    int stdin_wr;  /* -1 once closed */
    int stdout_rd; /* -1 once EOF/closed */
    ProcBuf linebuf; /* buffered stdout bytes; [line_head, len) not yet returned */
    int64_t line_head;    /* start of the unreturned bytes in linebuf */
    int64_t line_scanned; /* bytes from line_head known to hold no '\n' */
    int reaped;
    int32_t exit_code;
    int closed; /* set by lyric_process_piped_close (issue #6975) */
} LyricPipedProc;

/* Spawn the child; returns the handle, or NULL if the OS spawn itself
 * failed (no handle to free in that case -- unlike the async op above,
 * there is no separate "spawn_failed" flag to thread through, since
 * nothing is ever returned to the Lyric side to free). */
void* lyric_process_piped_spawn(const char* path, LyricList* args) {
    LyricPipedProc* p = (LyricPipedProc*)calloc(1, sizeof(LyricPipedProc));
    if (!p) lyric_panic_msg("OOM starting piped process", "lyric_process.c", __LINE__);
    p->stdin_wr = -1;
    p->stdout_rd = -1;
    p->exit_code = -1;
    pid_t pid = spawn_piped(path, args, &p->stdout_rd, &p->stdin_wr);
    if (pid < 0) {
        free(p);
        return NULL;
    }
    p->pid = pid;
    return p;
}

/* Reads and buffers from the child's stdout until a complete line is
 * available (blocking -- see the handle's own comment above), the child
 * closes stdout, or a hard read error occurs. A trailing '\r'
 * immediately before '\n' is stripped (CRLF -> LF, matching .NET's
 * `StreamReader.ReadLine()` and the JVM twin's own byte-level line
 * splitter). On end-of-stream, a final buffered partial line (no
 * trailing newline) is returned once more, then this returns 0 (no more
 * lines) on every subsequent call. Returns 1 with *out_line set on a
 * line, 0 at true end-of-stream. */
int32_t lyric_process_piped_read_line(void* raw, LyricString** out_line) {
    return lyric_process_piped_read_line_within(raw, out_line, -1);
}

/* Waits until stdout is readable or `deadline_ns` (a
 * lyric_monotonic_nanos() instant) passes. Returns 1 when readable (or at
 * end of stream / on error -- the following read() reports which), 0 on
 * timeout. */
static int piped_wait_readable(int fd, int64_t deadline_ns) {
    for (;;) {
        int64_t remaining_ns = deadline_ns - lyric_monotonic_nanos();
        if (remaining_ns <= 0) return 0;
        int64_t ms = (remaining_ns + 999999) / 1000000;
        if (ms > 2147483647) ms = 2147483647;
        struct pollfd pfd;
        pfd.fd = fd;
        pfd.events = POLLIN;
        pfd.revents = 0;
        int rc = poll(&pfd, 1, (int)ms);
        if (rc > 0) return 1;
        if (rc < 0 && errno != EINTR) return 1;
    }
}

/* Non-blocking readiness check: 1 when a read on `fd` would not block
 * (data, end of stream or an error to report), 0 otherwise. */
static int piped_ready_now(int fd) {
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    int rc;
    do {
        rc = poll(&pfd, 1, 0);
    } while (rc < 0 && errno == EINTR);
    return rc != 0;
}

/* Once the deadline has passed, a bounded read still takes bytes that are
 * already in the pipe, so a zero or expired budget returns a line the child
 * has already written (#7523). Draining is capped at one default pipe's
 * worth so a child that keeps writing cannot stretch the wait. */
#define PIPED_LATE_DRAIN_MAX 65536

/* lyric_process_piped_read_line with a bound: waits at most `timeout_ms`
 * milliseconds (a negative value waits without one) for a complete line.
 * Returns 1 with *out_line set on a line, 0 at end of stream, 2 on timeout
 * (issue #7451). Bytes of an incomplete line read before the deadline stay
 * in `linebuf`, so a timed-out read loses nothing: the next read returns the
 * line once it is complete. */
int32_t lyric_process_piped_read_line_within(void* raw, LyricString** out_line, int32_t timeout_ms) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    int64_t deadline_ns = timeout_ms < 0 ? -1 : lyric_monotonic_nanos() + (int64_t)timeout_ms * 1000000;
    int64_t late_bytes = 0;
    int past_deadline = 0;
    for (;;) {
        /* Resume the newline search where the previous call stopped, and
         * return lines by advancing line_head instead of memmoving the tail
         * after every line (#7277): a burst of K lines costs one pass. */
        int64_t head = p->line_head;
        int64_t from = head + p->line_scanned;
        const uint8_t* nl = NULL;
        if (from < p->linebuf.len) {
            nl = (const uint8_t*)memchr(p->linebuf.data + from, '\n', (size_t)(p->linebuf.len - from));
        }
        if (nl) {
            int64_t i = (int64_t)(nl - p->linebuf.data);
            int64_t end = i;
            if (end > head && p->linebuf.data[end - 1] == '\r') end--;
            *out_line = lyric_string_from_literal(p->linebuf.data + head, end - head);
            p->line_head = i + 1;
            p->line_scanned = 0;
            if (p->line_head == p->linebuf.len) {
                p->linebuf.len = 0;
                p->line_head = 0;
            }
            return 1;
        }
        p->line_scanned = p->linebuf.len - head;
        if (p->stdout_rd < 0) {
            int64_t rest = p->linebuf.len - head;
            p->linebuf.len = 0;
            p->line_head = 0;
            p->line_scanned = 0;
            if (rest > 0) {
                *out_line = lyric_string_from_literal(p->linebuf.data + head, rest);
                return 1;
            }
            return 0;
        }
        /* Compact before growing, so the buffer never holds more than the
         * one unterminated line plus the next chunk. */
        if (head > 0) {
            int64_t rest = p->linebuf.len - head;
            memmove(p->linebuf.data, p->linebuf.data + head, (size_t)rest);
            p->linebuf.len = rest;
            p->line_head = 0;
        }
        if (deadline_ns >= 0 && !piped_wait_readable(p->stdout_rd, deadline_ns)) {
            if (late_bytes >= PIPED_LATE_DRAIN_MAX || !piped_ready_now(p->stdout_rd)) return 2;
            past_deadline = 1;
        }
        uint8_t chunk[4096];
        ssize_t n;
        do {
            n = read(p->stdout_rd, chunk, sizeof(chunk));
        } while (n < 0 && errno == EINTR);
        if (n > 0) {
            procbuf_append(&p->linebuf, chunk, n);
            if (past_deadline) late_bytes += n;
            continue;
        }
        /* EOF (n == 0) or a hard read error: no more bytes will ever
         * arrive on this fd. */
        close(p->stdout_rd);
        p->stdout_rd = -1;
    }
}

/* Write one line (content + '\n') to the child's stdin, blocking until
 * the whole line is accepted by the pipe. Returns 0 on success, -2 if
 * stdin was already closed (lyric_process_piped_close_stdin), and -1 if
 * the write failed (broken pipe: the child is gone, or a hard write
 * error). */
int32_t lyric_process_piped_write_line(void* raw, LyricString* line) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    if (p->stdin_wr < 0) return -2;
    int64_t len = line ? lyric_string_len(line) : 0;
    const uint8_t* data = line ? LYRIC_STRING_DATA(line) : NULL;
    int64_t off = 0;
    while (off < len) {
        ssize_t n = stdin_write(p->stdin_wr, data + off, (size_t)(len - off));
        if (n > 0) {
            off += n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return -1; /* EPIPE or a hard error -- child gone */
        }
    }
    uint8_t nl = (uint8_t)'\n';
    ssize_t n;
    do {
        n = stdin_write(p->stdin_wr, &nl, 1);
    } while (n < 0 && errno == EINTR);
    return n == 1 ? 0 : -1;
}

/* The bytes of one byte-level read: everything already buffered by an
 * earlier line read when there is any, otherwise at most this many bytes
 * from one read(2). */
#define PIPED_READ_CHUNK 65536

/* Takes the buffered stdout bytes line reads have not returned yet, so
 * line and byte reads on one handle share one buffer and never reorder or
 * drop a byte. NULL when nothing is buffered. */
static LyricList* piped_take_buffered(ProcBuf* b, int64_t* head, int64_t* scanned) {
    int64_t rest = b->len - *head;
    if (rest <= 0) return NULL;
    LyricList* out = lyric_list_from_bytes(b->data + *head, rest);
    b->len = 0;
    *head = 0;
    *scanned = 0;
    return out;
}

/* Reads raw stdout bytes, waiting at most `timeout_ms` milliseconds (a
 * negative value waits without a bound). *status is 1 when the returned
 * list holds at least one byte, 0 at end of stream and 2 on timeout; the
 * list is empty unless *status is 1. Bytes an earlier line read buffered
 * are returned first, in one piece. A timed-out read consumes nothing, and
 * like the line read it still takes bytes already in the pipe once the
 * deadline has passed, so a zero budget returns output the child has
 * already written. */
LyricList* lyric_process_piped_read_bytes_within(void* raw, int32_t timeout_ms, int32_t* status) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    LyricList* buffered = piped_take_buffered(&p->linebuf, &p->line_head, &p->line_scanned);
    if (buffered) {
        *status = 1;
        return buffered;
    }
    if (p->stdout_rd < 0) {
        *status = 0;
        return lyric_list_from_bytes(NULL, 0);
    }
    if (timeout_ms >= 0) {
        int64_t deadline_ns = lyric_monotonic_nanos() + (int64_t)timeout_ms * 1000000;
        if (!piped_wait_readable(p->stdout_rd, deadline_ns) && !piped_ready_now(p->stdout_rd)) {
            *status = 2;
            return lyric_list_from_bytes(NULL, 0);
        }
    }
    uint8_t* chunk = (uint8_t*)malloc(PIPED_READ_CHUNK);
    if (!chunk) lyric_panic_msg("out of memory reading a piped child's stdout", "lyric_process.c", __LINE__);
    ssize_t n;
    do {
        n = read(p->stdout_rd, chunk, PIPED_READ_CHUNK);
    } while (n < 0 && errno == EINTR);
    if (n > 0) {
        LyricList* out = lyric_list_from_bytes(chunk, (int64_t)n);
        free(chunk);
        *status = 1;
        return out;
    }
    free(chunk);
    /* EOF or a hard read error: no more bytes will arrive (the line read
     * treats both the same way). */
    close(p->stdout_rd);
    p->stdout_rd = -1;
    *status = 0;
    return lyric_list_from_bytes(NULL, 0);
}

/* Writes `data` (a list of byte cells) to the child's stdin exactly as
 * given, with no newline appended, blocking until the pipe accepts all of
 * it. Same results as lyric_process_piped_write_line: 0, -2 when stdin was
 * already closed, -1 when the write failed. */
int32_t lyric_process_piped_write_bytes(void* raw, LyricList* data) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    if (p->stdin_wr < 0) return -2;
    int64_t len = data ? data->len : 0;
    if (len <= 0) return 0;
    uint8_t* buf = (uint8_t*)malloc((size_t)len);
    if (!buf) lyric_panic_msg("out of memory writing a piped child's stdin", "lyric_process.c", __LINE__);
    for (int64_t i = 0; i < len; i++) {
        buf[i] = (uint8_t)(data->data[i] & 0xff);
    }
    int64_t off = 0;
    int32_t rc = 0;
    while (off < len) {
        ssize_t n = stdin_write(p->stdin_wr, buf + off, (size_t)(len - off));
        if (n > 0) {
            off += n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            rc = -1;
            break;
        }
    }
    free(buf);
    return rc;
}

/* True while the child has not yet been observed to exit (a
 * nonblocking WNOHANG reap -- the same technique lyric_process_pump
 * uses -- caches the exit status the first time it's seen so a later
 * lyric_process_piped_exit_code/wait_exit call doesn't need to reap
 * again, which would fail with ECHILD). */
int32_t lyric_process_piped_is_alive(void* raw) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    if (p->reaped) return 0;
    int status = 0;
    pid_t w;
    do {
        w = waitpid(p->pid, &status, WNOHANG);
    } while (w < 0 && errno == EINTR);
    if (w == p->pid) {
        p->exit_code = status_to_exit_code(status);
        p->reaped = 1;
        return 0;
    }
    return 1;
}

/* Forcibly terminate the child's whole process group (D-N-025, same
 * rationale as lyric_process_kill) and reap it (blocking -- the child
 * is dead or dying, so the reap completes promptly). Idempotent-safe:
 * a no-op once the child is already reaped. Always returns 0 -- unlike
 * lyric_process_kill, there is no timeout/#5107 "was it really our
 * kill" distinction to report here, since this handle has no deadline
 * concept the caller could confuse a natural exit with. */
int32_t lyric_process_piped_kill(void* raw) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    if (p->reaped) return 0;
    if (kill(-p->pid, SIGKILL) != 0) {
        kill(p->pid, SIGKILL);
    }
    int status = 0;
    pid_t w;
    do {
        w = waitpid(p->pid, &status, 0);
    } while (w < 0 && errno == EINTR);
    p->exit_code = w == p->pid ? status_to_exit_code(status) : -1;
    p->reaped = 1;
    return 0;
}

/* Block up to `timeout_ms` milliseconds (a negative value blocks with
 * no deadline) for the child to exit. Returns 1 if it exited within
 * the deadline (or had already exited), 0 on timeout. */
int32_t lyric_process_piped_wait_exit(void* raw, int32_t timeout_ms) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    if (p->reaped) return 1;
    if (timeout_ms < 0) {
        int status = 0;
        pid_t w;
        do {
            w = waitpid(p->pid, &status, 0);
        } while (w < 0 && errno == EINTR);
        if (w == p->pid) {
            p->exit_code = status_to_exit_code(status);
            p->reaped = 1;
            return 1;
        }
        return 0;
    }
    int64_t deadline_ns = lyric_monotonic_nanos() + (int64_t)timeout_ms * 1000000;
    for (;;) {
        int status = 0;
        pid_t w;
        do {
            w = waitpid(p->pid, &status, WNOHANG);
        } while (w < 0 && errno == EINTR);
        if (w == p->pid) {
            p->exit_code = status_to_exit_code(status);
            p->reaped = 1;
            return 1;
        }
        if (lyric_monotonic_nanos() >= deadline_ns) return 0;
        struct timespec sleep_ts = {0, 1000000}; /* 1ms */
        nanosleep(&sleep_ts, NULL);
    }
}

/* Only meaningful after lyric_process_piped_is_alive reports 0 (or
 * lyric_process_piped_wait_exit returned 1) -- -1 otherwise (the child
 * has not been reaped yet, so no real exit code exists to report). */
int32_t lyric_process_piped_exit_code(void* raw) {
    return ((LyricPipedProc*)raw)->exit_code;
}

/* Close only the child's stdin (signals EOF to the child without
 * touching its stdout) -- useful for a batch-style child that reads
 * until EOF, then writes its complete output and exits. Idempotent-safe
 * (a no-op once already closed). */
int32_t lyric_process_piped_close_stdin(void* raw) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    if (p->stdin_wr >= 0) {
        close(p->stdin_wr);
        p->stdin_wr = -1;
    }
    return 0;
}

/* Close the child's stdin/stdout pipes and release the handle. Does NOT
 * itself wait for or kill the child (matching the dotnet/JVM twins'
 * hostPipedClose contract exactly -- neither one reaps/kills either) --
 * a caller that needs the child gone calls
 * lyric_process_piped_kill/wait_exit first.
 *
 * Genuinely idempotent (issue #6975), unlike an earlier version of this
 * function that unconditionally free()'d `p`: a second call on the same
 * handle then read-and-freed already-freed memory, a real double-free/
 * use-after-free a caller following this function's own "safe to call
 * during best-effort cleanup" doc comment could trigger directly. Fixed
 * the same way lyric_process_piped_kill/is_alive/close_stdin above are
 * already idempotent -- a guard flag checked before touching anything --
 * but with one necessary difference: this function must NOT actually
 * free(p) itself. Doing so would leave nothing left to safely check on a
 * genuine second call (there is no way to test "was this pointer already
 * freed" by dereferencing that same pointer -- that IS a use-after-free).
 * So `p` (a small, fixed-size struct) is deliberately retained for the
 * rest of the process's life once closed, exactly the same sanctioned,
 * disclosed, bounded-and-proven-safe LeakSanitizer suppression pattern
 * `lyric_lsan_ignore_leak`'s own doc comment already establishes for the
 * analogous #6802 case -- not a general leak, a one-time few dozen bytes
 * per piped-process handle traded for provable memory safety against a
 * real double-free class of bug. The fds and line buffer -- the actually
 * scarce resources -- are still fully released on first close. */
void lyric_process_piped_close(void* raw) {
    LyricPipedProc* p = (LyricPipedProc*)raw;
    if (p->closed) return;
    p->closed = 1;
    if (p->stdin_wr >= 0) {
        close(p->stdin_wr);
        p->stdin_wr = -1;
    }
    if (p->stdout_rd >= 0) {
        close(p->stdout_rd);
        p->stdout_rd = -1;
    }
    free(p->linebuf.data);
    p->linebuf.data = NULL;
    p->linebuf.len = 0;
    p->linebuf.cap = 0;
    p->line_head = 0;
    p->line_scanned = 0;
    lyric_lsan_ignore_leak(p);
}
