/* lyric_guard_test.c - guarded calls (lyric_guarded_call, D1509): a panic raised by compiled code
 * inside one is recovered on this thread; locks are released; hidden or untracked panics still
 * abort.  Its own program so the AddressSanitizer and ThreadSanitizer runs (make test-asan-guard,
 * make test-tsan) check it with leak detection on: a recovery that corrupted the heap or raced fails
 * them.  Run via `make -C lyric-rt test`.
 */
#if defined(__linux__)
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
#endif

/* Compiled code raises recoverable panics; so does this file. */
#define LYRIC_PANIC_RECOVERABLE
#include "lyric_rt.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define LYRIC_GUARD_TEST_MANY 40

static int failures = 0;

#define CHECK(cond)                                                        \
    do {                                                                   \
        if (!(cond)) {                                                     \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                    \
        }                                                                  \
    } while (0)

#if !defined(_WIN32)
static char trap_kind(LyricString* s) {
    return s->len > 0 ? (char)LYRIC_STRING_DATA(s)[0] : '?';
}

static int trap_rest_is(LyricString* s, const char* expect) {
    size_t n = strlen(expect);
    return (size_t)s->len == n + 1 && memcmp(LYRIC_STRING_DATA(s) + 1, expect, n) == 0;
}
#endif

static void* guard_ok_body(void* arg) {
    int* hits = (int*)arg;
    (*hits)++;
    return NULL;
}

static void* guard_panic_body(void* arg) {
    int* hits = (int*)arg;
    (*hits)++;
    lyric_panic_msg("boom-marker", "guard_test.l", 7);
}

static void* guard_nested_inner(void* arg) {
    (void)arg;
    lyric_panic_msg("inner-boom", "guard_test.l", 8);
}

static void* guard_nested_outer(void* arg) {
    int* state = (int*)arg;
    *state = lyric_guarded_call(guard_nested_inner, NULL) == 1 ? 1 : -1;
    lyric_panic_msg("outer-boom", "guard_test.l", 9);
}

typedef struct {
    void* held;
    void* kept;
    void* more[LYRIC_GUARD_TEST_MANY];
} guard_locks;

static void* guard_locking_body(void* arg) {
    guard_locks* g = (guard_locks*)arg;
    lyric_mutex_lock(g->held);
    lyric_mutex_lock(g->held); /* re-entrant: two levels to release */
    lyric_gate_lock();
    lyric_panic_msg("locked-boom", "guard_test.l", 10);
}

typedef struct {
    void* mutex;
    void* done;
    int got;
} guard_probe;

static void* guard_probe_thread(void* arg) {
    guard_probe* p = (guard_probe*)arg;
    lyric_mutex_lock(p->mutex);
    lyric_gate_lock();
    lyric_gate_unlock();
    lyric_mutex_unlock(p->mutex);
    p->got = 1;
    lyric_sem_post(p->done);
    return NULL;
}

/* A second thread can take the lock and the gate within two seconds. */
static int guard_released(void* mutex) {
    guard_probe p;
    p.mutex = mutex;
    p.done = lyric_alloc((uint64_t)lyric_sem_size());
    lyric_sem_init(p.done, 0);
    p.got = 0;
    int64_t tid = 0;
    if (lyric_thread_create(&tid, guard_probe_thread, &p) != 0) return 0;
    int woke = lyric_sem_timedwait(p.done, 2000000000LL) == 1;
    if (woke) lyric_thread_join(tid, NULL);
    lyric_sem_destroy(p.done);
    lyric_free(p.done);
    return woke && p.got;
}

static void* guard_shadow_inner(void* arg) {
    (void)arg;
    void* saved = lyric_guard_shadow_enter(); /* a callback from C: hides the record */
    lyric_panic_msg("shadowed-boom", "guard_test.l", 11);
    lyric_guard_shadow_leave(saved);
    return NULL;
}

static void* guard_shadow_body(void* arg) {
    (void)arg;
    void* entry = lyric_guard_shadow_enter(); /* the guarded call's own trampoline: a no-op */
    guard_shadow_inner(NULL);
    lyric_guard_shadow_leave(entry);
    return NULL;
}

static void* guard_shadow_restored_body(void* arg) {
    int* state = (int*)arg;
    void* entry = lyric_guard_shadow_enter();
    void* saved = lyric_guard_shadow_enter();
    lyric_guard_shadow_leave(saved); /* the callback returned: the record is back */
    lyric_guard_shadow_leave(entry);
    *state = 1;
    lyric_panic_msg("restored-boom", "guard_test.l", 12);
}

static void* guard_many_locks_body(void* arg) {
    guard_locks* g = (guard_locks*)arg;
    for (int i = 0; i < LYRIC_GUARD_TEST_MANY; i++) lyric_mutex_lock(g->more[i]);
    lyric_panic_msg("many-boom", "guard_test.l", 13);
}

static void* guard_many_locks_ok_body(void* arg) {
    guard_locks* g = (guard_locks*)arg;
    for (int i = 0; i < LYRIC_GUARD_TEST_MANY; i++) lyric_mutex_lock(g->more[i]);
    for (int i = 0; i < LYRIC_GUARD_TEST_MANY; i++) lyric_mutex_unlock(g->more[i]);
    return NULL;
}

static void* guard_tramp_nested_body(void* arg) {
    int* state = (int*)arg;
    void* a = lyric_guard_shadow_enter(); /* the outer call's entry */
    /* An inner guarded call made from inside a callback frame has no record to inherit: its own
     * record stands, and a panic in it recovers to it. */
    *state = lyric_guarded_call(guard_nested_inner, NULL);
    lyric_guard_shadow_leave(a);
    return NULL;
}

static void test_guarded_call(void) {
    int hits = 0;
    CHECK(lyric_guarded_call(guard_ok_body, &hits) == 0);
    CHECK(hits == 1);

    CHECK(lyric_guarded_call(guard_panic_body, &hits) == 1);
    CHECK(hits == 2);
    LyricString* msg = lyric_guarded_message();
    CHECK(msg->len > 0 && memcmp(LYRIC_STRING_DATA(msg), "boom-marker (guard_test.l:7)", (size_t)msg->len) == 0);
    lyric_release(msg);
    /* The thread is usable again, any number of times. */
    for (int i = 0; i < 1000; i++) CHECK(lyric_guarded_call(guard_panic_body, &hits) == 1);
    CHECK(lyric_guarded_call(guard_ok_body, &hits) == 0);

    /* Nested: the inner call recovers to itself, the outer to the outer. */
    int state = 0;
    CHECK(lyric_guarded_call(guard_nested_outer, &state) == 1);
    CHECK(state == 1);
    msg = lyric_guarded_message();
    CHECK(memcmp(LYRIC_STRING_DATA(msg), "outer-boom", 10) == 0);
    lyric_release(msg);

    /* Locks locked inside the call (two levels of one, and the gate) are released; a lock taken
     * before the call and held across it is still held after. */
    guard_locks g;
    memset(&g, 0, sizeof g);
    g.held = lyric_alloc((uint64_t)lyric_mutex_size());
    lyric_mutex_init(g.held);
    g.kept = lyric_alloc((uint64_t)lyric_mutex_size());
    lyric_mutex_init(g.kept);
    lyric_mutex_lock(g.kept);
    CHECK(lyric_guarded_call(guard_locking_body, &g) == 1);
    CHECK(guard_released(g.held));
    lyric_mutex_unlock(g.kept); /* still ours: aborts the test run if the recovery had released it */
    lyric_mutex_destroy(g.held);
    lyric_free(g.held);
    lyric_mutex_destroy(g.kept);
    lyric_free(g.kept);

    /* A call that took more locks than the table tracks and returned normally does not make
     * later calls on the thread unrecoverable. */
    {
        guard_locks many;
        memset(&many, 0, sizeof many);
        for (int i = 0; i < LYRIC_GUARD_TEST_MANY; i++) {
            many.more[i] = lyric_alloc((uint64_t)lyric_mutex_size());
            lyric_mutex_init(many.more[i]);
        }
        CHECK(lyric_guarded_call(guard_many_locks_ok_body, &many) == 0);
        CHECK(lyric_guarded_call(guard_panic_body, &hits) == 1);
        for (int i = 0; i < LYRIC_GUARD_TEST_MANY; i++) {
            lyric_mutex_destroy(many.more[i]);
            lyric_free(many.more[i]);
        }
    }

    /* A panic that a callback frame hides still recovers once the callback returned. */
    state = 0;
    CHECK(lyric_guarded_call(guard_shadow_restored_body, &state) == 1);
    CHECK(state == 1);

    /* A guarded call made from within a callback frame stands on its own. */
    state = -1;
    CHECK(lyric_guarded_call(guard_tramp_nested_body, &state) == 0);
    CHECK(state == 1);
}

#if !defined(_WIN32)
/* Panics that must still abort, observed through the panic trap's forked child:
 * the child reports 'P' when it aborted, 'R' when the panic was recovered. */
static void* guard_bad_unlock_body(void* arg) {
    lyric_mutex_unlock(arg); /* never locked: a runtime-internal panic */
    return NULL;
}

static void test_guarded_call_aborts(void) {
    int64_t h = lyric_panic_trap_enter();
    if (h == 0) {
        lyric_panic_msg("no-record-boom", "guard_test.l", 20);
    }
    LyricString* r = lyric_panic_trap_join(h);
    CHECK(trap_kind(r) == 'P' && trap_rest_is(r, "no-record-boom"));
    lyric_release(r);

    /* Hidden by a callback frame: the panic aborts. */
    h = lyric_panic_trap_enter();
    if (h == 0) {
        (void)lyric_guarded_call(guard_shadow_body, NULL);
        lyric_panic_trap_child_done();
    }
    r = lyric_panic_trap_join(h);
    CHECK(trap_kind(r) == 'P' && trap_rest_is(r, "shadowed-boom"));
    lyric_release(r);

    /* More locks than the table tracks: abandoning the frames could strand one, so it aborts. */
    h = lyric_panic_trap_enter();
    if (h == 0) {
        guard_locks g;
        memset(&g, 0, sizeof g);
        for (int i = 0; i < LYRIC_GUARD_TEST_MANY; i++) {
            g.more[i] = lyric_alloc((uint64_t)lyric_mutex_size());
            lyric_mutex_init(g.more[i]);
        }
        (void)lyric_guarded_call(guard_many_locks_body, &g);
        lyric_panic_trap_child_done();
    }
    r = lyric_panic_trap_join(h);
    CHECK(trap_kind(r) == 'P' && trap_rest_is(r, "many-boom"));
    lyric_release(r);

    /* A panic of runtime-internal code is not recoverable: an unlock of a lock that is not held
     * inside a guarded call aborts. */
    h = lyric_panic_trap_enter();
    if (h == 0) {
        void* m = lyric_alloc((uint64_t)lyric_mutex_size());
        lyric_mutex_init(m);
        (void)lyric_guarded_call(guard_bad_unlock_body, m);
        lyric_panic_trap_child_done();
    }
    r = lyric_panic_trap_join(h);
    CHECK(trap_kind(r) == 'P' && trap_rest_is(r, "unlock of a lock that is not held"));
    lyric_release(r);
}
#endif

int main(void) {
    test_guarded_call();
#if !defined(_WIN32)
    test_guarded_call_aborts();
#endif
    if (failures > 0) {
        fprintf(stderr, "lyric_guard_test: %d failure(s)\n", failures);
        return 1;
    }
    printf("lyric_guard_test: all tests passed\n");
    return 0;
}
