/* lyric_rt.h — public header for the Lyric native runtime (lyric_rt.a).
 *
 * The runtime provides the four cross-cutting ARC intrinsics (D-N-011),
 * the string representation (D-N-006), weak-reference upgrade support,
 * the List/Map collection kernels (D-N-012), and the platform helpers
 * that abstract POSIX constants and struct layouts that differ between
 * Linux and macOS (native/plan/05-ffi-design.md).
 *
 * Every heap-allocated Lyric value begins with the LyricObjectHeader
 * (rc, weak count, dtor — 16 bytes); header offset is 0 so (void*)obj is
 * the header.  Objects whose rc equals INT32_MAX are static (string
 * literals, zero-capture closures) and are never retained, released,
 * weak-counted, or freed.
 */
#ifndef LYRIC_RT_H
#define LYRIC_RT_H

/* The runtime ABI version (docs/76 section 6).  Bump it for any change to an
 * object layout, a runtime entry point's signature or its ownership rule, and
 * with it the lyric_rt_abi_v<N> symbol and Lyric.LlvmIr.runtimeAbiVersion. */
#define LYRIC_RT_ABI 1

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* ── Object header ─────────────────────────────────────────────────── */

/* Memory order of the strong and weak count decrements.  Every build decrements with release and
 * issues an acquire fence on the final decrement.  ThreadSanitizer does not model standalone
 * fences, so it would report the free of an object whose last reference another thread dropped as
 * a race; a sanitized build therefore decrements with acq_rel, which is equivalent for the
 * program and visible to the sanitizer.  Normal builds keep the cheaper release + fence. */
#if defined(__SANITIZE_THREAD__)
#define LYRIC_TSAN_BUILD 1
#elif defined(__has_feature)
#if __has_feature(thread_sanitizer)
#define LYRIC_TSAN_BUILD 1
#endif
#endif
#ifdef LYRIC_TSAN_BUILD
#define LYRIC_RC_DEC_ORDER memory_order_acq_rel
#else
#define LYRIC_RC_DEC_ORDER memory_order_release
#endif

typedef struct {
    _Atomic int32_t rc;    /* strong reference count; INT32_MAX = static sentinel */
    _Atomic int32_t weak;  /* weak-ref count, plus 1 while any strong ref lives */
    void (*dtor)(void*);   /* destructor; may be NULL; must not free(obj)  */
} LyricObjectHeader;

/* The codegen models this header as the explicit LLVM struct
 * `{ i32, i32, i8* }` (llvm_codegen.l `addArcHeader`), so the two sides agree
 * on every target pointer width: LP64 gives 16 bytes with dtor at offset 8,
 * ILP32 (wasm32) gives 12 bytes with dtor at offset 8.  These assertions make
 * breaking that ABI contract a compile error. */
_Static_assert(offsetof(LyricObjectHeader, rc) == 0,
               "rc must be the first header word");
_Static_assert(offsetof(LyricObjectHeader, weak) == sizeof(int32_t),
               "weak must directly follow rc");
_Static_assert(offsetof(LyricObjectHeader, dtor) == 2 * sizeof(int32_t),
               "dtor must directly follow weak (no padding before it on LP64 or ILP32)");

/* ── ARC intrinsics (D-N-011) ──────────────────────────────────────── */

/* malloc + abort-on-OOM.  All Lyric heap allocation goes through here. */
void* lyric_alloc(uint64_t size);

/* The IEEE 754 bit pattern of a binary32 / binary64 value and back, every
 * bit kept (NaN payloads included).  Std.Math.floatToBits and co. */
int32_t lyric_float_to_bits(float x);
float lyric_float_from_bits(int32_t bits);
int64_t lyric_double_to_bits(double x);
double lyric_double_from_bits(int64_t bits);

/* Bytes this thread has allocated through lyric_alloc (Std.Bench). */
int64_t lyric_rt_allocated_bytes(void);

/* free() for a raw lyric_alloc buffer that is NOT an ARC object (no header).
 * Used for a protected type's runtime-sized mutex buffer (D-N-017); ARC
 * objects are freed by lyric_release, never this.  No-op on NULL. */
void lyric_free(void* p);

/* Mark a raw malloc'd/lyric_alloc'd block (`p` must be the exact pointer
 * returned by the allocator) as a deliberate, provably-safe retention
 * LeakSanitizer should not report as a leak -- see lyric_rt.c's own doc
 * comment on this function for the full reasoning (`_kernel_native/
 * http_server.l`'s `stopListener`, issue #6802, and
 * `lyric_process_piped_close`, issue #6975, are the two callers).
 * A no-op in a non-ASan build. No-op on NULL. */
void lyric_lsan_ignore_leak(void* p);

/* Defined by the runtime so that an object compiled for another runtime ABI
 * version fails to link (docs/76 section 6). */
extern const int32_t lyric_rt_abi_v1;

/* Atomic rc increment.  No-op on NULL and on static objects. */
void lyric_retain(void* obj);

/* Atomic rc decrement; at zero runs the destructor then frees the
 * allocation.  No-op on NULL and on static objects. */
void lyric_release(void* obj);

/* Pure ptrtoint/inttoptr, no dereference — lets a `.l` file stash a
 * pointer it must retain past its own frame (e.g. a retained closure
 * environment handed to `pthread_create`) as the `Long` this codebase's
 * "Long-as-pointer-handle" idiom already stores every other long-lived
 * native handle as, since a bare `NativePtr[T]` record/union field is
 * rejected outright by the N0100 mode-checker rule. */
int64_t lyric_ptr_to_long(void* p);
void* lyric_long_to_ptr(int64_t v);

/* Writes "lyric panic at <file>:<line>: <msg>" to stderr and aborts, unless a
 * guarded call is active on this thread (see lyric_guarded_call below), in
 * which case the panic ends that call instead.  Compiled Lyric code (contract
 * failures, explicit panics, bounds checks) calls this one. */
_Noreturn void lyric_panic_msg(const char* msg, const char* file, int32_t line);

/* The panic of runtime-internal code: always writes the message and aborts,
 * never recovers.  A runtime translation unit may hold a pthread mutex, a
 * half-built structure or a foreign frame when it panics, so none of it can be
 * abandoned.  Every lyric-rt source file that includes this header therefore
 * has its `lyric_panic_msg` calls mapped here, except a file that defines
 * LYRIC_PANIC_RECOVERABLE before the include to say that its panics are
 * raised with no lock held (lyric_string.c, lyric_collections.c: bounds and
 * overflow checks a Lyric program triggers, lyric_rt.c). */
_Noreturn void lyric_panic_abort(const char* msg, const char* file, int32_t line);
#ifndef LYRIC_PANIC_RECOVERABLE
#define lyric_panic_msg lyric_panic_abort
#endif

/* ── Guarded calls (docs/decisions D1509) ──────────────────────────────
 * `--target native` has no unwinding (D-N-003), but a server must survive a
 * panicking request handler.  lyric_guarded_call runs `start(arg)` with a
 * recovery point on this thread: a panic raised by compiled code inside it
 * (and not inside a scheduler-run task or a callback from C, below) copies its
 * message, releases every Lyric mutex the thread locked inside the call,
 * longjmps back and returns 1; a normal return gives 0.  Nothing else on the
 * abandoned frames runs: their ARC references leak and `defer` blocks do not
 * execute.  With no guarded call active a panic aborts as before.  The call
 * nests.  `start` is the usual closure callback: its trampoline's call to
 * lyric_guard_shadow_enter is what tells the guard that this entry is its own,
 * so a C function used as `start` must make that call first.
 *
 * lyric_guarded_message returns the message of the last panic this thread
 * recovered from (a fresh string).
 *
 * lyric_guard_shadow_enter/leave hide the recovery point: the callback
 * trampoline of a closure that C calls back (a foreign frame must not be
 * longjmp'd over) and every task the scheduler resumes (it may run on a
 * thread blocked in a handler, and must not be abandoned) call them, so a
 * panic there aborts.  The trampoline that lyric_guarded_call itself calls
 * is the one exception.  On wasm32-wasi nothing can be recovered:
 * lyric_guarded_call is a direct call.
 *
 * lyric_guard_note_lock/unlock are called by the mutex primitives so the
 * recovery can release what the abandoned frames held. */
int32_t lyric_guarded_call(void* (*start)(void*), void* arg);

/* A compiled `try` (D1584): lyric_try_enter pushes a recovery record and returns its jump buffer, which the
 * compiled frame passes to `_setjmp`; lyric_try_exit pops it on every normal way out of the block; after a
 * panic lyric_try_caught returns the panic's message (a fresh string) and frees the record.  The same rules
 * as lyric_guarded_call apply to what a recovery runs and releases.  Not emitted for wasm32. */
void* lyric_try_enter(void);
void lyric_try_exit(void);
/* For `finally` under a panic: lyric_try_take keeps the recovered panic (after the recovery, before anything
 * else runs), and lyric_try_rethrow raises it again. */
void* lyric_try_take(void);
_Noreturn void lyric_try_rethrow(void* held);
void* lyric_guard_shadow_enter(void);
void lyric_guard_shadow_leave(void* saved);
void lyric_guard_note_lock(void* m);
void lyric_guard_note_unlock(void* m);
void lyric_guard_note_gate_lock(void);
void lyric_guard_note_gate_unlock(void);

/* ── Strings (D-N-006) ─────────────────────────────────────────────── */

/* UTF-8 bytes follow the struct inline in the same allocation. */
typedef struct {
    _Atomic int32_t rc;
    _Atomic int32_t weak;
    void (*dtor)(void*);
    int64_t len;   /* byte count of the UTF-8 data (no terminator)       */
    int64_t cap;   /* allocated data bytes (>= len; may include a NUL)   */
} LyricString;

#define LYRIC_STRING_DATA(s) ((uint8_t*)((LyricString*)(s) + 1))

LyricString* lyric_string_from_literal(const uint8_t* data, int64_t len);

/* The message of the last panic this thread recovered in lyric_guarded_call. */
LyricString* lyric_guarded_message(void);
LyricString* lyric_try_caught(void);

/* Panic trap (Std.PanicTrapHost, D608): `Std.Testing.assertPanics` on native.
 * lyric_panic_trap_enter forks like fork(2): 0 in the child (its panics now
 * report to the parent instead of aborting), a positive handle in the parent,
 * -1 when the pipe cannot be made, -2 when fork fails, -3 when the target has
 * neither fork nor a recovery point (wasm32-wasi), -4 when it has no fork but
 * the caller can catch the panic in process (Windows, D1693).  The child runs the body, then calls lyric_panic_trap_child_done.
 * The parent calls lyric_panic_trap_join(handle), which returns a string whose
 * first byte is 'R' (body returned), 'P' (panicked; the rest is the message) or
 * 'F' (the body killed the process some other way; the rest says how). */
int64_t lyric_panic_trap_enter(void);
_Noreturn void lyric_panic_trap_child_done(void);
LyricString* lyric_panic_trap_join(int64_t handle);
LyricString* lyric_string_concat(LyricString* a, LyricString* b);
int64_t      lyric_string_len(LyricString* s);
uint8_t      lyric_string_byte_at(LyricString* s, int64_t idx);
/* `s[i]` bracket indexing (#6237): `idx` is a byte offset (matching
 * `.length`/`.substring`'s byte-indexed model, D-N-006); the return value
 * is the full Unicode scalar value decoded via UTF-8 iteration starting at
 * that offset, not the raw byte — see lyric_string.c for the rationale. */
int32_t      lyric_string_char_at(LyricString* s, int64_t idx);
int32_t      lyric_string_eq(LyricString* a, LyricString* b);
int32_t      lyric_string_cmp(LyricString* a, LyricString* b);
void         lyric_string_dtor(void* obj);

/* Integer / float formatting helpers used by the codegen's toString
 * lowering.  Each returns a fresh rc=1 string. */
LyricString* lyric_string_from_int(int64_t v);
LyricString* lyric_string_from_uint(uint64_t v);
LyricString* lyric_string_from_float(double v);
LyricString* lyric_string_from_float32(float v);
LyricString* lyric_string_from_bool(int32_t v);
LyricString* lyric_string_from_char(int32_t codepoint);
LyricString* lyric_string_substring(LyricString* s, int64_t start, int64_t len);

/* `x` in fixed-point notation with `decimals` (0..100) places, rounded half to
 * even over the exact binary value, with "NaN", "Infinity" and "-Infinity" for
 * the non-finite values and "." as the separator (Std.Format.formatFixed). */
LyricString* lyric_double_format_fixed(double x, int32_t decimals);

/* Trim / case-conversion / search intrinsics behind `.trim()`, `.toLower()`,
 * `.indexOf()`, `.startsWith()`, `.contains()`, `.endsWith()` (#6588).  Each
 * returns a fresh rc=1 value (the two String-returning ones) or a plain
 * scalar; none release their input (borrows, ARC Rule 5).
 *
 * `lyric_string_trim` strips leading/trailing code points from the Unicode
 * White_Space set — the same code-point list as
 * `lyric-stdlib/std/char.l::isWhiteSpace`, kept in sync by hand since this
 * runtime has no dependency on the self-hosted stdlib.
 *
 * `lyric_string_to_lower`/`lyric_string_to_upper` apply the Unicode
 * *simple* case mapping (no context-sensitive `SpecialCasing.txt` rules —
 * no locale-conditional Turkish/Azeri dotless-I folding of plain ASCII I,
 * no German ß expansion, no final-sigma positional form) across the FULL
 * Unicode Character Database (#6779, widening D-progress-831's original
 * five-script table) via a generated binary-search table — see
 * `scripts/gen_unicode_case_tables.py` and
 * `lyric_unicode_case_tables.inc`. Every other code point passes through
 * unchanged.
 *
 * `lyric_string_index_of` / `_contains` / `_starts_with` / `_ends_with`
 * compare raw UTF-8 bytes (ordinal, no normalization or collation), matching
 * this runtime's existing byte-indexed `.length`/`.substring` model
 * (D-N-006).  An empty needle/prefix/suffix matches everywhere, mirroring
 * the dotnet/JVM twins.  `_index_of` returns the byte offset of the first
 * match, or -1 when absent (the sentinel `Std.String.indexOf` wraps into
 * `Option[Int]`).  `_last_index_of` is the backward variant: the byte
 * offset of the LAST match, or -1 when absent; an empty needle matches at
 * `haystack.length` (not 0), mirroring the dotnet/JVM twins'
 * `LastIndexOf("")`/`lastIndexOf("")`. */
LyricString* lyric_string_trim(LyricString* s);
LyricString* lyric_string_to_lower(LyricString* s);
LyricString* lyric_string_to_upper(LyricString* s);
/* Unicode classification and simple case mapping of one code point, for
 * `Std.Char` on the native target (#6858). The predicates answer by general
 * category (letter = Lu/Ll/Lt/Lm/Lo, digit = Nd, upper = Lu, lower = Ll,
 * punctuation = Pc/Pd/Ps/Pe/Pi/Pf/Po, control = Cc), 1 or 0; an unassigned,
 * surrogate or negative code point answers 0. The case mappings return the
 * code point itself when it has none. */
int32_t      lyric_char_is_letter(int32_t cp);
int32_t      lyric_char_is_digit(int32_t cp);
int32_t      lyric_char_is_upper(int32_t cp);
int32_t      lyric_char_is_lower(int32_t cp);
int32_t      lyric_char_is_punctuation(int32_t cp);
int32_t      lyric_char_is_control(int32_t cp);
/* The Unicode general category of `cp`, numbered Lu Ll Lt Lm Lo Mn Mc Me Nd Nl No Pc Pd Ps Pe Pi Pf Po Sm Sc Sk
 * So Zs Zl Zp Cc Cf Cs Co from 0, and 29 when unassigned (Std.RegexEngine). */
int32_t      lyric_char_category(int32_t cp);
int32_t      lyric_char_to_upper(int32_t cp);
int32_t      lyric_char_to_lower(int32_t cp);
int64_t      lyric_string_index_of(LyricString* haystack, LyricString* needle);
int64_t      lyric_string_last_index_of(LyricString* haystack, LyricString* needle);
/* Forward search starting at byte offset `from` (Std.String.indexOfFrom,
 * #7258): the byte offset of the first match at or after `from`, or -1.
 * An empty needle matches at `from`.  Panics unless 0 <= from <= length;
 * the Lyric wrapper states the same bound as a `requires:`. */
int64_t      lyric_string_index_of_from(LyricString* haystack, LyricString* needle, int64_t from);
/* ASCII case-insensitive comparison (Std.String.equalsCaseInsensitive,
 * #7269): 1 when equal after folding A-Z to a-z, 0 when both strings are
 * pure ASCII and differ, -1 when either contains a byte >= 0x80 (the caller
 * then compares full lowercase forms).  Never allocates. */
int32_t      lyric_string_ascii_case_compare(LyricString* a, LyricString* b);
int32_t      lyric_string_starts_with(LyricString* s, LyricString* prefix);
int32_t      lyric_string_contains(LyricString* haystack, LyricString* needle);
int32_t      lyric_string_ends_with(LyricString* s, LyricString* suffix);

/* One-sided variants of `lyric_string_trim` (#6240), sharing its
 * `White_Space` code-point set. */
LyricString* lyric_string_trim_start(LyricString* s);
LyricString* lyric_string_trim_end(LyricString* s);

/* Replace all non-overlapping occurrences of `oldValue` with `newValue`,
 * left to right, ordinal byte comparison (#6240).  An empty `oldValue` is
 * a no-op — see lyric_string.c for why (dotnet throws, JVM interleaves;
 * this runtime copies neither host-specific quirk). */
LyricString* lyric_string_replace(LyricString* s, LyricString* oldValue, LyricString* newValue);

/* NUL-terminated copy of the string data (malloc'd; pair with
 * lyric_cstring_free).  For C APIs taking const char*. */
const char* lyric_string_to_cstring(LyricString* s);
void        lyric_cstring_free(const char* p);

/* ── Weak references (04-arc-design.md §NativeWeak) ────────────────── */

/* Attempts to atomically increment rc iff it is still > 0.  Returns the
 * object pointer on success (caller now holds a strong ref), NULL when
 * the object is already dead.  Static objects always upgrade.
 *
 * Safe against a concurrently-releasing strong ref: while any weak
 * reference is held the header allocation is kept alive by the weak
 * count (below), so this read of rc never touches freed memory. */
void* lyric_weak_upgrade(void* raw);

/* Increment the weak-reference count.  Called when a NativeWeak is born or
 * copied.  No-op on NULL and static objects. */
void lyric_weak_retain(void* obj);

/* Decrement the weak-reference count; frees the allocation once it reaches
 * zero.  The strong path (lyric_release) drops the implicit weak count after
 * running the destructor, so the object is freed by whichever of the last
 * strong release or the last weak release happens last.  No-op on NULL and
 * static objects. */
void lyric_weak_release(void* obj);

/* Initialise the weak count to 1 (the implicit weak held while strong refs
 * live) at object birth.  Codegen calls this right after storing rc=1 and the
 * dtor, because the weak field sits in the header's alignment padding, which
 * the generated LLVM struct type does not name. */
void lyric_weak_init(void* obj);

/* ── Collections (D-N-012) ─────────────────────────────────────────── */

/* List: dynamic array.  Element ownership is declared at construction
 * via a tri-state flag (#5545): 0 means elements are scalar
 * bit-patterns stored as-is (Int/Long/Float/Bool widened to 64 bits by
 * the codegen); 1 means every element is a STRONG ARC pointer that the
 * list retains (lyric_retain) on push and releases (lyric_release) on
 * removal / destruction; 2 means every element is a NativeWeak[T]
 * pointer that the list retains/releases via the WEAK-count variants
 * (lyric_weak_retain/lyric_weak_release) instead — holding a weak
 * reference in a list must never keep its target strongly alive. */
typedef struct {
    _Atomic int32_t rc;
    _Atomic int32_t weak;
    void (*dtor)(void*);
    int64_t*        data;  /* 8-byte slots: scalars or pointers */
    int64_t         len;
    int64_t         cap;
    int32_t         elems_are_refs; /* 0 = scalar, 1 = strong ref, 2 = weak ref (#5545) */
} LyricList;

LyricList* lyric_list_new(int32_t elems_are_refs);
/* A fresh scalar list holding `len` bytes from `data`, sized once. */
LyricList* lyric_list_from_bytes(const uint8_t* data, int64_t len);
/* The UTF-8 bytes of `s` as a fresh scalar list (`Std.Encoding.encodeUtf8`
 * on native, whose strings are already UTF-8); NULL gives an empty list. */
LyricList* lyric_string_utf8_bytes(LyricString* s);
void       lyric_list_push(LyricList* list, int64_t val);
void       lyric_list_insert(LyricList* list, int64_t idx, int64_t val);  /* panics unless 0 <= idx <= len */
int64_t    lyric_list_get(LyricList* list, int64_t idx);   /* panics OOB; does NOT retain */
void       lyric_list_set(LyricList* list, int64_t idx, int64_t val);
void       lyric_list_remove_at(LyricList* list, int64_t idx);
int64_t    lyric_list_len(LyricList* list);
void       lyric_list_clear(LyricList* list);
/* Fresh rc=1 shallow copy: same elems_are_refs flag; ref elements are
 * retained by the copy.  Backs slice[T] <-> List[T] bridging (the two
 * share this representation on the native target, D-N-015) and the
 * snapshot semantics of `.toArray()`.  A NULL `src` defensively yields
 * a fresh empty scalar list rather than crashing (#4851). */
LyricList* lyric_list_copy(LyricList* src);
/* `.slice(start, stop)` (#6104): fresh rc=1 half-open [start, stop)
 * sub-copy; panics "slice(start, end) requires 0 <= start <= end <=
 * length" out of bounds, matching the MSIL/JVM twins. */
LyricList* lyric_list_slice(LyricList* src, int64_t start, int64_t stop);
/* `.concat(other)` (#6104): fresh rc=1 list holding every element of
 * `a` then every element of `b`; never mutates either input. */
LyricList* lyric_list_concat(LyricList* a, LyricList* b);
/* Mutating bulk append: pushes every element of `src` onto `dst` with
 * one grow and one memcpy (#7269).  `src == dst` doubles the list. */
void       lyric_list_append_all(LyricList* dst, LyricList* src);
/* `.append(x)` (#6104): fresh rc=1 copy of `src` with `x` pushed on the
 * end; never mutates `src` (unlike `.add`/`lyric_list_push`). */
LyricList* lyric_list_append(LyricList* src, int64_t val);
void       lyric_list_dtor(void* obj);

/* ── Buffer (D185, docs/67 §4.4) ───────────────────────────────────────
 * `buffer[T]`: a refcounted, contiguous, runtime-length sequence of `Plain`
 * elements stored packed after the header, so its bytes can be handed to C.
 * The codegen models it as the LLVM struct
 * `{ i32, i32, i8*, i64 len, i64 elem_size, [0 x T] }` and reads the length
 * and addresses elements itself; only construction and the copy-on-write
 * step live here.  A `Plain` element holds no reference, so there is no
 * per-element ownership and no destructor. */
typedef struct {
    _Atomic int32_t rc;
    _Atomic int32_t weak;
    void (*dtor)(void*);
    int64_t         len;
    int64_t         elem_size;
    _Alignas(16) uint8_t data[];
} LyricBuffer;

/* Fresh rc=1 buffer of `len` zeroed elements of `elem_size` bytes; panics on a
 * negative length or a size that overflows. */
LyricBuffer* lyric_buffer_new(int64_t len, int64_t elem_size);
/* Fresh rc=1 copy of `src` (a NULL `src` yields NULL). */
LyricBuffer* lyric_buffer_copy(LyricBuffer* src);
/* The buffer a write may modify, as an owned (+1) reference: `b` itself,
 * retained, when it is the only reference, otherwise a fresh copy.  The
 * copy-on-write step of `b[i] = v` (docs/67 §4.4). */
LyricBuffer* lyric_buffer_unique(LyricBuffer* b);

/* Concatenate every element of a List[String] into one fresh rc=1 string,
 * allocated once from the summed lengths — the native backing for
 * Std.String.StringBuilder (#7257).  Borrows `parts` (ARC Rule 5). */
LyricString* lyric_string_concat_list(LyricList* parts);

/* Map: open-addressing hash map.  Keys are either LyricString* (hashed
 * with SipHash-2-4 over the UTF-8 data) or 64-bit scalars (Fibonacci
 * hashing), chosen at construction — keys are never weak, so
 * `keys_are_strings` stays a plain boolean. Values follow the same
 * tri-state scalar/strong-ref/weak-ref rule as list elements (#5545):
 * `vals_are_refs` is 0 (scalar), 1 (strong ref), or 2 (weak ref). */
typedef struct LyricMap LyricMap;

LyricMap* lyric_map_new(int32_t keys_are_strings, int32_t vals_are_refs);
/* A map whose keys are ARC objects (a union, a record, a boxed value) hashed
 * and compared by the given functions over the key's 64-bit slot (#8167): the
 * compiler synthesises them per key type to implement D172's equality. The map
 * holds a strong reference to every key. */
LyricMap* lyric_map_new_custom(int32_t vals_are_refs, uint64_t (*key_hash)(int64_t), int32_t (*key_eq)(int64_t, int64_t));
/* As lyric_map_new_custom for scalar keys (floats): the key slot holds the value, not a reference. */
LyricMap* lyric_map_new_scalar_custom(int32_t vals_are_refs, uint64_t (*key_hash)(int64_t), int32_t (*key_eq)(int64_t, int64_t));
/* Hash helpers the synthesised key functions call: `lyric_hash_mix` folds
 * `x` into `h`; the others hash a String by text and a Float/Double so that
 * both zeros hash alike and every NaN does (D172). */
uint64_t  lyric_hash_mix(uint64_t h, uint64_t x);
uint64_t  lyric_string_hash(LyricString* s);
uint64_t  lyric_hash_double(double v);
uint64_t  lyric_hash_float(float v);
void      lyric_map_set(LyricMap* map, int64_t key, int64_t val);
/* Returns 1 and writes the value through out_val when present; 0 otherwise. */
int32_t   lyric_map_get(LyricMap* map, int64_t key, int64_t* out_val);
int32_t   lyric_map_contains(LyricMap* map, int64_t key);
int32_t   lyric_map_remove(LyricMap* map, int64_t key);
int64_t   lyric_map_len(LyricMap* map);
void      lyric_map_clear(LyricMap* map);
int32_t   lyric_map_contains_value(LyricMap* map, int64_t val);
int32_t   lyric_map_contains_string_value(LyricMap* map, int64_t val);
/* Allocated slot capacity (power of two, 0 when empty).  For tests
 * asserting the tombstone-churn resize keeps capacity bounded. */
int64_t   lyric_map_cap(LyricMap* map);
/* Fresh rc=1 snapshot lists of the occupied keys / values (entries
 * retained by the list when ref-typed).  O(capacity), not O(len):
 * each walks every bucket of the open-addressing table, occupied or
 * not — fine for the compiler's small maps, worth knowing before
 * calling in a hot loop over a map that grew large and then shrank. */
LyricList* lyric_map_keys(LyricMap* map);
LyricList* lyric_map_values(LyricMap* map);
/* Structural equality (D172): equal sizes, and every key of `a` is present in
 * `b` with a value `val_eq` accepts. `val_eq` compares two 64-bit value slots;
 * the compiler synthesises it per value type. */
/* Hashes consistent with the equalities above: a map's entries fold
 * order-independently, a list's elements in order. `key_hash`/`val_hash`/
 * `elem_hash` hash one 64-bit slot. */
uint64_t  lyric_map_hash(LyricMap* m, uint64_t (*key_hash)(int64_t), uint64_t (*val_hash)(int64_t));
uint64_t  lyric_list_hash(LyricList* l, uint64_t (*elem_hash)(int64_t));
int32_t   lyric_map_equal(LyricMap* a, LyricMap* b, int32_t (*val_eq)(int64_t, int64_t));
void      lyric_map_dtor(void* obj);

/* ── Console (lyric_posix.c) ───────────────────────────────────────── */

/* Write the whole string (resp. one '\n') to the file descriptor,
 * retrying on EINTR and partial writes.  Best-effort: errors other
 * than EINTR abandon the write (console output is a best-effort
 * effect in Lyric — see Std.Console). */
void lyric_console_write(int32_t fd, LyricString* s);
void lyric_console_write_newline(int32_t fd);
/* `s` followed by '\n' in one writev(2) (falling back to write loops on a
 * partial write), so `println` costs one syscall. Best-effort like the two
 * above; NULL or empty `s` writes just the newline. */
void lyric_console_write_line(int32_t fd, LyricString* s);
/* Write raw bytes verbatim (no text encoding applied) to the file
 * descriptor, retrying on EINTR/partial writes like the String writers
 * above. For callers that frame their own wire protocol over stdout (e.g.
 * the LSP Content-Length writer, #7510) and must not have their bytes
 * reinterpreted or re-encoded by a text writer. NULL or empty `data` is a
 * no-op. Best-effort, like the rest of this console boundary. */
void lyric_console_write_bytes(int32_t fd, LyricList* data);

/* Console input from fd 0 (Std.Console's stdin reader and readLine).
 * Reads are unbuffered: nothing past what a call returns is consumed,
 * except the one byte a line read looks ahead after a bare '\r', which
 * the next read of either kind returns first.
 *
 * lyric_stdin_wait: 1 when a read would not block (bytes, end of stream,
 * or an error to report), 0 after `timeout_ms` with nothing to read, -1
 * on a poll failure.  A negative `timeout_ms` waits without a bound.
 *
 * lyric_stdin_read: one read(2) of up to `max` bytes (blocking); an empty
 * list is end of stream.  *ok is 0 on a read failure.
 *
 * lyric_stdin_read_line: the next line without its terminator ("\n",
 * "\r\n" or a lone '\r') in *out, returning 1; 0 at end of stream with
 * no bytes read; -1 on a read failure.  A final line with no terminator
 * is returned as a line. */
int32_t     lyric_stdin_wait(int32_t timeout_ms);
LyricList*  lyric_stdin_read(int32_t max, int32_t* ok);
int32_t     lyric_stdin_read_line(LyricString** out);

/* ── Platform helpers (lyric_posix.c; lyric_win32.c on Windows) ────── */

/* open(2) flag values differ across platforms (O_CREAT is 0x40 on Linux,
 * 0x200 on macOS); expose them as functions so the Lyric kernel layer
 * never hardcodes a platform table. */
int32_t lyric_o_rdonly(void);
int32_t lyric_o_wronly(void);
int32_t lyric_o_rdwr(void);
int32_t lyric_o_creat(void);
int32_t lyric_o_trunc(void);
int32_t lyric_o_append(void);

/* st_size via stat(2) — the stat struct layout is architecture-specific,
 * so the kernel layer calls this instead of declaring stat directly.
 * Returns -1 when the path cannot be stat'ed. */
int64_t lyric_file_size(const char* path);

/* Fixed-width wrappers over libc entry points whose C signatures use size_t /
 * ssize_t (32-bit on wasm32) or are variadic (open).  The Lyric kernel layer
 * declares these instead of the raw libc symbols so an extern's declared
 * widths are identical on every target. */
int64_t lyric_write_fd(int32_t fd, const void* buf, int64_t n);
int64_t lyric_read_fd(int32_t fd, void* buf, int64_t n);
int32_t lyric_open_fd(const char* path, int32_t flags, int32_t mode);
int64_t lyric_cstr_len(const char* s);
void* lyric_malloc_raw(int64_t n);

/* close / unlink / mkdir / rmdir with the POSIX return convention (0, or -1
 * with errno set).  The kernel layer binds these rather than the raw libc
 * names: Windows has no `mkdir(path, mode)`, and its narrow-character path
 * functions take the ANSI code page where these take UTF-8 (docs/67 G9).
 * `mode` is ignored on Windows. */
int32_t lyric_close_fd(int32_t fd);
int32_t lyric_unlink(const char* path);
int32_t lyric_mkdir(const char* path, int32_t mode);
int32_t lyric_rmdir(const char* path);

/* Sleep the calling thread for at least `ns` nanoseconds (no-op when
 * ns <= 0), resuming after a signal interrupts it. */
void lyric_sleep_nanos(int64_t ns);

/* Give up the rest of the calling thread's time slice (a no-op on
 * single-threaded wasm32-wasi). */
void lyric_thread_yield(void);

/* sizeof(pthread_mutex_t) for the running platform, so protected-type
 * codegen can size the inline mutex slot without a hardcoded table. */
int32_t lyric_mutex_size(void);

/* pthread_mutex wrappers for protected types.  `m` points at the inline
 * mutex slot inside the protected object. */
void lyric_mutex_init(void* m);
void lyric_mutex_lock(void* m);
void lyric_mutex_unlock(void* m);
void lyric_mutex_destroy(void* m);

/* Destroy and free a malloc'd lock slot; NULL is a no-op.  The destructor hook
 * of `Std.HttpServerHost.Mutex` (`@nativeDtor`). */
void lyric_mutex_free(void* m);

/* One process-wide lock, statically allocated: it is never created or freed,
 * so a thread can always take it, however late.  It exists for the one
 * question an object with a freed lock cannot answer about itself: is the
 * object still there (Std.HttpServerHost.lifetimeGateLock, #9349).  Not
 * reentrant; hold it only for a short, non-blocking critical section.  A
 * no-op on single-threaded wasm32-wasi. */
void lyric_gate_lock(void);
void lyric_gate_unlock(void);

/* The slot is a monitor (reentrant lock plus the condition a `when:` barrier
 * waits on).  lyric_mutex_wait, called with the lock held, releases it at
 * every level, blocks until another thread calls lyric_mutex_notify_all, and
 * reacquires it at the same depth; it may wake spuriously, so a barrier is
 * re-tested in a loop.  lyric_mutex_notify_all wakes every waiter and needs
 * the lock held.  On wasm32-wasi a wait panics (no other thread could make
 * the barrier true) and a notify does nothing. */
void lyric_mutex_wait(void* m);
void lyric_mutex_notify_all(void* m);

/* sizeof(the counting-semaphore struct) for the running platform (a
 * pthread_mutex_t + pthread_cond_t + int32 count — POSIX unnamed
 * semaphores, sem_init, are not implemented on macOS).  Mirrors
 * lyric_mutex_size's "size/init/op.../destroy" shape so a caller can
 * lyric_alloc(lyric_sem_size()) a buffer without a hardcoded struct
 * layout — used by _kernel_native/http_server.l (#6104) for the
 * blocking pull queue and the per-request completion signal. */
int32_t lyric_sem_size(void);

/* Counting-semaphore wrappers. `s` points at a buffer of at least
 * lyric_sem_size() bytes. lyric_sem_wait blocks until the count is
 * positive, then decrements it; lyric_sem_post increments the count and
 * wakes one waiter. lyric_sem_trywait is the non-blocking variant:
 * decrements and returns 1 only if the count is already positive right
 * now, otherwise returns 0 immediately without waiting — used to drain
 * exactly the currently-unclaimed credits without ever blocking on a
 * post that will never come (#6796). */
void lyric_sem_init(void* s, int32_t initial);
void lyric_sem_wait(void* s);
int32_t lyric_sem_trywait(void* s);
/* lyric_sem_timedwait waits at most `timeout_ns` (monotonic) for a credit:
 * takes one and returns 1, or returns 0 on timeout. */
int32_t lyric_sem_timedwait(void* s, int64_t timeout_ns);
void lyric_sem_post(void* s);

void lyric_sem_destroy(void* s);

/* Destroy and free a malloc'd semaphore slot; NULL is a no-op.  The destructor
 * hook of `Std.HttpServerHost.Semaphore` (`@nativeDtor`). */
void lyric_sem_free(void* s);

/* Condition variables.  `c` points at a buffer of at least lyric_cond_size()
 * bytes; `m` is a mutex slot set up by lyric_mutex_init that the caller holds
 * (a wait releases every nested level and restores the depth).
 * A wait atomically releases `m`, blocks until signalled, and reacquires `m`
 * before returning; it may wake spuriously, so a caller re-tests its
 * predicate in a loop.  lyric_cond_timedwait gives up after `timeout_ns`
 * nanoseconds of the monotonic clock (a negative or zero timeout does not
 * block) and returns 1 when it was woken, 0 when it timed out; either way `m`
 * is held again on return.  lyric_cond_signal wakes one waiter and
 * lyric_cond_broadcast all of them; neither needs `m` held.  On wasm32-wasi
 * (one thread) nothing can signal: a wait panics and a timed wait sleeps out
 * its timeout and returns 0. */
int32_t lyric_cond_size(void);
void lyric_cond_init(void* c);
void lyric_cond_wait(void* c, void* m);
int32_t lyric_cond_timedwait(void* c, void* m, int64_t timeout_ns);
void lyric_cond_signal(void* c);
void lyric_cond_broadcast(void* c);
void lyric_cond_destroy(void* c);

/* One process-wide condition variable paired with the lock behind
 * lyric_global_lock/unlock, for state a module guards with that lock and
 * cannot give a lock of its own (a bundled stdlib package has no module
 * state).  The caller holds the global lock; the wait releases it while
 * blocked and reacquires it, with the same spurious-wakeup and timeout
 * contract as lyric_cond_wait / lyric_cond_timedwait.  Every waiter shares
 * the one condition, so a state change wakes them all (broadcast) and each
 * re-tests its own predicate. */
void lyric_global_cond_wait(void);
int32_t lyric_global_cond_timedwait(int64_t timeout_ns);
void lyric_global_cond_broadcast(void);

/* Thread spawn/join with fixed-width handles (pthread_t is 32-bit on wasm32,
 * where wasi-libc has no threads at all: the unsupported twin fails every
 * create with EAGAIN).  `tid` receives an opaque handle; both return 0 on
 * success or an errno value. */
int32_t lyric_thread_create(int64_t* tid, void* (*start)(void*), void* arg);
int32_t lyric_thread_join(int64_t tid, void** retval);

/* Start `start(arg)` on a detached thread nobody joins.  The caller retains
 * `arg` (a Lyric closure) first; the thread releases it after `start`
 * returns, so a fire-and-forget background task neither leaks its closure
 * nor needs a join.  Returns 0 on success or an errno value, in which case
 * the thread never ran and the caller still owns its retain. */
int32_t lyric_thread_spawn_detached(void* (*start)(void*), void* arg);

/* ── Data-parallel loops (lyric_parallel.c, docs/67 G8) ────────────────
 * Threads a parallel loop uses: the pool's workers plus the calling thread.  The count is the
 * processor count, or `LYRIC_THREADS` when that names a positive integer; the pool starts on the
 * first call.  1 on wasm32-wasi. */
int32_t lyric_parallel_threads(void);
/* Runs `body(i, ud)` for every i in [0, count) across the pool and the caller, and returns when
 * every call has finished.  Indices are handed out one at a time, so uneven work balances.  One
 * loop runs at a time (another caller waits), and a body that starts a loop runs it serially, so
 * nesting cannot deadlock.  `body` must be safe to run concurrently for distinct indices. */
void lyric_parallel_for(int64_t count, void (*body)(int64_t, void*), void* ud);

/* One process-wide lock for the short critical sections of stdlib kernels that
 * keep no module state of their own (Std.Task's flags and child lists).  Never
 * hold it across a blocking call. */
void lyric_global_lock(void);
void lyric_global_unlock(void);

/* A per-thread slot holding one retained Lyric object.  Set
 * retains the new object and releases the previous one (NULL clears it); get
 * returns the object with a new reference the caller owns (NULL when empty).
 * `has` is 1 when an object is held.  Std.Task's ambient cancellation token. */
void lyric_thread_ref_set(void* obj);
void* lyric_thread_ref_get(void);
int32_t lyric_thread_ref_has(void);
void lyric_thread_ref_clear(void);

/* Milliseconds since the Unix epoch (CLOCK_REALTIME). */
int64_t lyric_epoch_millis(void);
/* Nanoseconds since the Unix epoch (CLOCK_REALTIME) — the native
 * Std.Time Instant representation (D-N-027); int64 covers years
 * ~1678..2262. */
int64_t lyric_epoch_nanos(void);
/* Monotonic nanoseconds (CLOCK_MONOTONIC). */
int64_t lyric_monotonic_nanos(void);

/* Fill buf with n cryptographically secure random bytes.  Returns 0 on
 * success, -1 on failure.  getrandom(2) on Linux, getentropy on macOS. */
int32_t lyric_secure_random(uint8_t* buf, int64_t n);

/* A fresh list of `n` bytes from the OS entropy source; panics when the
 * source fails (a broken CSPRNG is not recoverable). */
LyricList* lyric_secure_random_list(int64_t n);

/* A fresh version-4 (random) UUID as a fresh rc=1 LyricString in the
 * canonical lowercase hyphenated 36-char form — the native Uuid
 * representation (D-N-026).  Panics if the entropy source fails. */
LyricString* lyric_uuid_v4(void);

/* ── Files (lyric_fs.c) ────────────────────────────────────────────────
 *
 * `path` (and `old_path`/`new_path`) are NUL-terminated C strings — the
 * `_kernel_native/` wrapper obtains them via lyric_string_to_cstring /
 * withCString, the same convention as lyric_file_size above. All of
 * these are environmental-failure functions: they return -1 or NULL on
 * any OS-level failure (permissions, missing path, ...) and never panic.
 */

/* open(2) wrapper; retries on EINTR.  Returns the fd, or -1 on failure. */
int32_t lyric_file_open(const char* path, int32_t flags, int32_t mode);

/* close(2) wrapper.  Not retried on EINTR: on Linux and macOS the fd is
 * closed regardless of an EINTR return, so retrying risks closing an
 * unrelated fd reused by another thread.  Returns 0 on success, -1 on
 * failure. */
int32_t lyric_file_close(int32_t fd);

/* Reads the whole file at `path` into one fresh rc=1 LyricString.
 * Returns NULL if the file cannot be opened or read. */
LyricString* lyric_file_read_all(const char* path);

/* Status-returning variant for Lyric kernels (out-param via
 * nativeAddrOf): 0 and *out set on success; -1 on failure with *out
 * untouched. */
int32_t lyric_file_read_all_ok(const char* path, LyricString** out);

/* Whole-file read as a scalar LyricList, one byte per 64-bit slot (the
 * documented Phase-1 tradeoff for the single list layout, D-N-015).
 * ALWAYS returns a fresh rc=1 list (empty on failure); *ok reports
 * success (1/0).
 *
 * `ok` is int64_t*: the Lyric caller passes `NativePtr[Long]` (the address of
 * a `var ok: Long`, an i64 slot). A Lyric `Int` is 32-bit on native, so a
 * `NativePtr[Int]` here would be a 4-byte slot and an 8-byte write through it
 * would clobber the neighbouring stack slot (#4845). */
LyricList* lyric_file_read_bytes(const char* path, int64_t* ok);

/* Write every byte (one per 64-bit slot) of `data` to `path`; append
 * != 0 appends, else truncate-or-create (0644).  0 on success, -1 on
 * failure. */
int32_t lyric_file_write_bytes(const char* path, LyricList* data, int32_t append);

/* Writes every byte of `data` to `path`, creating the file (mode 0644)
 * if it does not exist.  `append` != 0 appends to an existing file;
 * otherwise the file is truncated first.  Returns 0 on success, -1 on
 * failure. */
int32_t lyric_file_write_all(const char* path, LyricString* data, int32_t append);

/* unlink(2) wrapper.  Returns 0 on success, -1 on failure. */
int32_t lyric_file_delete(const char* path);

/* rename(2) wrapper.  Returns 0 on success, -1 on failure. */
int32_t lyric_file_rename(const char* old_path, const char* new_path);

/* Returns 1 if `path` exists and is a regular file, 0 otherwise
 * (including a stat(2) failure or a non-regular-file path). */
int32_t lyric_file_exists(const char* path);

/* Last-modification time of `path` in nanoseconds since the Unix epoch
 * (issue #6961's opaque-timestamp prerequisite for Std.File.stat) --
 * the same representation Std.Time's native Instant uses (D-N-027), so
 * the Lyric-side FileTime twin is a direct field-for-field match.
 * Follows symlinks (stat, not lstat), matching lyric_file_exists /
 * lyric_dir_exists. 0 and *out_nanos set on success; -1 on failure
 * (missing path, or the conversion falling outside the representable
 * i64-nanosecond window) with *out_nanos untouched. */
int32_t lyric_file_mtime_epoch_nanos_ok(const char* path, int64_t* out_nanos);

/* ── Directories (lyric_fs.c) ──────────────────────────────────────── */

/* mkdir(2) wrapper; single level only (no `mkdir -p`), mode 0755.
 * Returns 0 on success, -1 on failure. */
int32_t lyric_dir_create(const char* path);

/* `mkdir -p`: creates `path` and any missing parents, mode 0755.  An
 * existing directory counts as success; an existing non-directory at the
 * path or any parent is a failure.  Returns 0 on success, -1 on failure. */
int32_t lyric_dir_create_all(const char* path);

/* rmdir(2) wrapper; the directory must be empty.  Returns 0 on success,
 * -1 on failure. */
int32_t lyric_dir_remove(const char* path);

/* Returns 1 if `path` exists and is a directory, 0 otherwise.  Follows
 * symlinks (stat), so a symlink to a directory counts as a directory. */
int32_t lyric_dir_exists(const char* path);

/* Returns 1 iff `path` is itself a directory WITHOUT following symlinks
 * (lstat); a symlink-to-directory returns 0.  Used by recursive delete
 * to unlink symlinks instead of descending into their targets. */
int32_t lyric_path_is_dir_nofollow(const char* path);

/* The canonical absolute form of `path`, with every symbolic link (and, on
 * Windows, junction) resolved and no `.`/`..` segments: POSIX realpath(3),
 * GetFinalPathNameByHandleW on Windows.  0 and *out set to a fresh rc=1
 * LyricString on success.  On failure *out is untouched and the result says
 * why: -1 when the path (or a link along it) names nothing, -2 for every
 * other failure (a link loop, permissions, memory). */
int32_t lyric_path_real_ok(const char* path, LyricString** out);

/* What `path` itself is, WITHOUT following a symbolic link (lstat; on
 * Windows the entry's own attributes, a reparse point counting as a link).
 * Used by the plugin signing listing (D248), which refuses links and
 * anything that is not a regular file or directory. */
#define LYRIC_PATH_KIND_MISSING 0
#define LYRIC_PATH_KIND_FILE    1 /* a regular file */
#define LYRIC_PATH_KIND_DIR     2
#define LYRIC_PATH_KIND_LINK    3 /* a symbolic link (or Windows reparse point) */
#define LYRIC_PATH_KIND_OTHER   4 /* a FIFO, socket or device */
int32_t lyric_path_kind_nofollow(const char* path);

/* Gives `path` mode 0755 (owner read/write/execute, everyone else read and
 * execute), for a plugin installer marking a native payload executable.
 * 0 on success, -1 when the file is missing or the mode cannot be set.  On
 * Windows, which has no execute bit, it only checks the file exists. */
int32_t lyric_file_set_executable(const char* path);

/* Lists the entries of the directory at `path` (skipping "." and
 * ".."), returning a fresh rc=1 LyricList of rc=1 LyricString* names
 * (list constructed with elems_are_refs = 1). Returns NULL if the
 * directory cannot be opened or a read error occurs partway through. */
LyricList* lyric_dir_list(const char* path);

/* Entry-name listing with the return-plus-ok-flag protocol: always a
 * fresh rc=1 list (empty on failure); *ok reports success (1/0).  `ok`
 * is int64_t*, as for lyric_file_read_bytes. */
LyricList* lyric_dir_list2(const char* path, int64_t* ok);

/* Per-entry classification codes lyric_dir_list_typed prepends to each
 * returned name, as a single ASCII digit ('0'/'1'/'2'). */
#define LYRIC_DIRENT_OTHER 0 /* neither a regular file nor a directory */
#define LYRIC_DIRENT_DIR   1
#define LYRIC_DIRENT_REG   2

/* Single-sweep entry-name-and-kind listing (#4856): like lyric_dir_list2,
 * but also classifies every entry via `readdir`'s `d_type` in the same
 * opendir/readdir pass, eliminating the caller's separate per-entry
 * `stat()` probe.  Each returned string is a single LYRIC_DIRENT_* digit
 * ('0', '1', or '2') followed by the bare entry name (e.g. "1subdir") —
 * a single fresh rc=1 LyricList via the same return-plus-ok-flag
 * protocol as lyric_dir_list2, deliberately NOT a second ref-typed
 * out-param (a List[T] out-param initialised Lyric-side before the FFI
 * call, as the kernel layer's `nativeAddrOf` convention requires, would
 * leak that initialiser the moment this function overwrites the slot —
 * see the matching note in file_host.l).  A symlink (DT_LNK) or an
 * entry whose filesystem leaves d_type unpopulated (DT_UNKNOWN) is
 * resolved with a single following stat(2), so classification matches
 * lyric_file_exists / lyric_dir_exists exactly (both follow symlinks) —
 * only the two-probe-per-entry cost is removed, not the
 * symlink-following semantics.  *ok reports success (1/0), matching
 * lyric_dir_list2. */
LyricList* lyric_dir_list_typed(const char* path, int64_t* ok);

/* ── Environment (lyric_fs.c) ──────────────────────────────────────── */

/* getenv(3) wrapper.  Returns a fresh rc=1 LyricString copy of the
 * value, or NULL if the variable is unset. */
LyricString* lyric_env_get(const char* name);

/* ── Config blocks (docs/25, #7435; lyric_config.c) ──────────────────────
 * Startup reads of a `config { }` field from its env var.  `env` is the var
 * name, `label` is "Block.field", `range_desc` the range text of a G0004
 * message.  An unset or empty var takes the default (or, without one, stops
 * startup: exit 78); an unparseable or out-of-range value stops startup the
 * same way.  The bool and string readers have no range. */
int32_t      lyric_config_int(LyricString* env, LyricString* label, LyricString* range_desc, int32_t has_default,
                              int32_t def, int32_t has_min, int64_t lo, int32_t has_max, int64_t hi,
                              int32_t upper_exclusive);
int64_t      lyric_config_long(LyricString* env, LyricString* label, LyricString* range_desc, int32_t has_default,
                               int64_t def, int32_t has_min, int64_t lo, int32_t has_max, int64_t hi,
                               int32_t upper_exclusive);
double       lyric_config_double(LyricString* env, LyricString* label, LyricString* range_desc, int32_t has_default,
                                 double def, int32_t has_min, double lo, int32_t has_max, double hi,
                                 int32_t upper_exclusive);
float        lyric_config_float(LyricString* env, LyricString* label, LyricString* range_desc, int32_t has_default,
                                float def, int32_t has_min, float lo, int32_t has_max, float hi,
                                int32_t upper_exclusive);
int32_t      lyric_config_bool(LyricString* env, LyricString* label, int32_t has_default, int32_t def);
LyricString* lyric_config_string(LyricString* env, LyricString* label, int32_t has_default, LyricString* def);

/* Status-returning variant for Lyric kernels: 0 and *out set when the
 * variable exists; -1 otherwise with *out untouched. */
int32_t lyric_env_get_ok(const char* name, LyricString** out);

/* setenv(3) wrapper (always overwrites an existing value).  Returns 0
 * on success, -1 on failure. */
int32_t lyric_env_set(const char* name, const char* value);

/* 1 when this runtime was built for Windows, else 0 (compile-time). */
int32_t lyric_env_is_windows(void);

/* Compile-time platform of this runtime, for Std.Plugin payload selection:
 * os 1 Linux, 2 macOS, 3 Windows, 0 other; arch 1 x86_64, 2 aarch64,
 * 0 other (wasm32 included). */
int32_t lyric_env_os_kind(void);
int32_t lyric_env_arch_kind(void);

/* getcwd(3) wrapper.  Returns a fresh rc=1 LyricString, or NULL on
 * failure. */
LyricString* lyric_env_cwd(void);

/* Status-returning variant for Lyric kernels: 0 and *out set on
 * success; -1 on failure with *out untouched. */
int32_t lyric_env_cwd_ok(LyricString** out);

/* Directory containing the running executable (issue #6937), matching
 * .NET's AppContext.BaseDirectory contract: readlink("/proc/self/exe")
 * on Linux, trailing directory separator included. *out set and 0
 * returned on success; -1 on failure (unsupported platform, or the
 * readlink/getcwd calls themselves failing) with *out untouched --
 * callers fall back to "" per Std.Environment's documented
 * empty-means-unavailable convention for this probe. */
int32_t lyric_env_app_base_directory_ok(LyricString** out);

/* ── Process arguments ─────────────────────────────────────────────── */

/* Capture argc/argv at process entry (the synthesised C main calls
 * this before Lyric main runs). */
void lyric_args_set(int32_t argc, char** argv);

/* Fresh rc=1 list of the captured argv strings (including argv[0],
 * the managed GetCommandLineArgs convention); empty if never set. */
LyricList* lyric_args_get(void);

/* ── Async task scheduler (lyric_async.c) ──────────────────────────────
 *
 * Cooperative scheduler for `async func` on the native target, single-threaded by
 * default and multi-threaded with LYRIC_ASYNC_THREADS=N (06-async-design.md; hot-task model — see lyric_async.c's
 * header comment for the full state machine and rc discipline).
 * `lyric_coro_resume`/`lyric_coro_destroy` are extern symbols that
 * generated IR defines as thin llvm.coro.* wrappers (CoroSplit's frame
 * fn-ptrs are `internal fastcc`, so C never calls them directly).
 */

typedef struct LyricTask {
    _Atomic int32_t rc;
    _Atomic int32_t weak;
    void (*dtor)(void*);
    void* coro_handle;        /* LLVM coro frame; destroyed by the dtor  */
    _Atomic int32_t state;    /* RUNNING/SLEEPING/WAITING/READY/COMPLETE */
    int64_t result;           /* 64-bit slot, valid when COMPLETE        */
    int32_t result_is_ref;    /* 0 scalar, 1 strong ref, 2 weak ref (#5545), 3 failed host task (result is the message String) */
    int64_t wake_deadline_ns; /* monotonic deadline while SLEEPING       */
    _Atomic(struct LyricTask*) waiters; /* lock-free stack of tasks parked on this task's completion; 1 once closed */
    struct LyricTask* next;    /* intrusive link (ready/sleeper/waiter)  */
    int32_t park_kind;         /* multi-threaded: registration recorded, not yet published */
    struct LyricTask* park_dep; /* the task a PARK_AWAIT registration waits on */
    int32_t counted;           /* multi-threaded: included in the scheduler's ready-or-running count */
    _Atomic int32_t joined;    /* multi-threaded: a lyric_task_block_on caller may be parked waiting for it */
    int64_t io_fd;             /* the descriptor a task waiting on the reactor waits on */
    int32_t io_events;         /* LYRIC_IO_READ / LYRIC_IO_WRITE it waits for */
    int64_t io_fd2;            /* a second descriptor it also waits on, or -1 */
    int32_t io_events2;
    int32_t io_result;         /* what the reactor saw: LYRIC_IO_* bits, 0 on timeout */
} LyricTask;

/* Fresh rc=1 RUNNING task (called in the coroutine prologue). */
LyricTask* lyric_task_new(void* coro_handle);
int32_t    lyric_task_is_complete(LyricTask* t);
/* Raw result slot; a ref-typed result is a borrow (task keeps its ref). */
int64_t    lyric_task_result(LyricTask* t);
/* Store the result (ref ownership transfers in) and wake all waiters. */
void       lyric_task_complete(LyricTask* t, int64_t result, int32_t result_is_ref);
/* Park the RUNNING task on `dep` / on a timer; suspend right after. */
void       lyric_async_await(LyricTask* waiter, LyricTask* dep);
void       lyric_async_sleep(LyricTask* t, int64_t ms);
/* The I/O reactor (#8494).  lyric_async_wait_fd parks the RUNNING task until
 * `fd` (a socket, or on POSIX any pollable descriptor) is ready for `events`
 * (LYRIC_IO_READ, LYRIC_IO_WRITE or both), or `timeout_ms` passes (negative:
 * no timeout); the caller suspends right after, as for lyric_async_sleep, and
 * reads the outcome with lyric_async_wait_fd_result once resumed: the ready
 * LYRIC_IO_* bits (LYRIC_IO_ERROR for an error or hang-up, which a read or
 * write then reports), or 0 on timeout.  lyric_fd_wait is the blocking form
 * for synchronous callers, with the same result.  Not available on wasm32. */
#define LYRIC_IO_READ  1
#define LYRIC_IO_WRITE 2
#define LYRIC_IO_ERROR 4
/* lyric_async_wait_fd2 / lyric_fd_wait2 also wait on `fd2` for `events2`
 * (an accept that a stop request on a wake pipe must interrupt); its bits come
 * back shifted left by LYRIC_IO_SECOND_SHIFT. */
#define LYRIC_IO_SECOND_SHIFT 4
void       lyric_async_wait_fd(LyricTask* t, int64_t fd, int32_t events, int64_t timeout_ms);
void       lyric_async_wait_fd2(LyricTask* t, int64_t fd, int32_t events, int64_t fd2, int32_t events2,
                                int64_t timeout_ms);
int32_t    lyric_async_wait_fd_result(LyricTask* t);
int32_t    lyric_fd_wait(int64_t fd, int32_t events, int64_t timeout_ms);
int32_t    lyric_fd_wait2(int64_t fd, int32_t events, int64_t fd2, int32_t events2, int64_t timeout_ms);
/* Multi-threaded scheduler (LYRIC_ASYNC_THREADS=N, N >= 2; docs/67 G8, D217).  A `spawn` call
 * site raises the hint, the callee's prologue asks whether to start deferred on a worker, and
 * every async call is followed by lyric_ramp_done so a registration recorded inside the ramp is
 * published once the coroutine has really suspended.  All three are no-ops in the default
 * single-threaded mode.  lyric_async_threads returns 1 when the multi-threaded scheduler is
 * active, else 0. */
void       lyric_spawn_hint(void);
int32_t    lyric_task_defer_start(LyricTask* t);
void       lyric_ramp_done(void);
int32_t    lyric_async_threads(void);
/* The processors this process may run on (`sysconf(_SC_NPROCESSORS_ONLN)`,
 * `GetActiveProcessorCount`), clamped to [1, 256]; 1 on wasm32-wasi. */
int32_t    lyric_processor_count(void);
/* Drive the scheduler until `root` completes (sync-context await). */
void       lyric_task_block_on(LyricTask* root);
/* Run every ready task without blocking (host-driven event loops).  Returns -1
 * when nothing is ready, sleeping or waiting on the host, -2 when the only
 * thing left is an operation the host has yet to finish (see lyric_host_task_*),
 * else ns until the earliest sleeper wakes. */
int64_t    lyric_sched_poll(void);

/* Operations the host finishes (docs/35 section 11, the wasm `module` shape): a
 * pending task a host import hands back, which Lyric code awaits like any other
 * task.  `lyric_host_task_new` returns a task with TWO refs (one for the caller
 * to hand on, one the host keeps); `lyric_host_task_finish` stores the result
 * (same ownership rule as lyric_task_complete), wakes the waiters and drops the
 * host's ref.  `lyric_host_task_fail` finishes it with an error message instead:
 * reading the result of a failed task panics with that message.  Both panic on a
 * task that is not pending. */
LyricTask* lyric_host_task_new(void);
void       lyric_host_task_finish(LyricTask* t, int64_t result, int32_t result_is_ref);
void       lyric_host_task_fail(LyricTask* t, LyricString* message);
int64_t    lyric_host_tasks_pending(void);
/* The task whose frame is executing (codegen reads it inside bodies). */
LyricTask* lyric_current_task(void);
void       lyric_set_current_task(LyricTask* t);

/* ── Process execution (lyric_process.c) ───────────────────────────── */

/* Runs `path` via fork + execvp (never a shell — no interpolation of
 * `path` or any argument), with argv built from `path` (as argv[0])
 * followed by the LyricString* elements of `args` in order.  `args`
 * may be NULL, meaning no arguments beyond argv[0].  stdout and stderr
 * are captured in full into fresh rc=1 LyricStrings.  stdin is always
 * piped (managed-twin parity): `stdin_content` (NULL or empty = no
 * content) is written interleaved with the output reads — no
 * pipe-buffer deadlock in either direction — then the write end
 * closes so the child reads EOF; content the child never reads is
 * silently dropped (EPIPE, matching the managed twin's absorbed
 * writer throw).  `timeout_ms` < 0 means no timeout; on expiry the
 * child's whole process group is SIGKILLed (the child runs in its own
 * group, so its descendants die with it — the managed twin's
 * Kill(entireProcessTree: true) semantics, D-N-025), captured output
 * is preserved, and *out_timed_out reports 1 unless the reap shows
 * the child had already exited normally (the #5107 contract).
 *
 * Returns 0 when the child was spawned and reaped successfully: then
 * *out_exit_code holds the child's exit status (a signal-terminated
 * child reports 128 + signal number, the shell convention),
 * *out_stdout and *out_stderr hold the captured output (ownership
 * transferred to the caller).  Returns -1 on a spawn/wait failure
 * (pipe/fork/waitpid failure); the out-params are left untouched. An
 * execvp failure inside the child (e.g. `path` not found) is not a
 * spawn failure: it is reported as exit code 127 with empty output,
 * matching shell convention. */
int32_t lyric_process_run(const char* path, LyricList* args,
                           LyricString* stdin_content, int32_t timeout_ms,
                           int32_t* out_exit_code,
                           LyricString** out_stdout,
                           LyricString** out_stderr,
                           int32_t* out_timed_out);

/* Runs `path` via fork + execvp (never a shell) with argv built as for
 * lyric_process_run, but the child inherits the caller's stdin, stdout,
 * stderr and process group.  Blocks until the child exits.  Returns 0 and
 * stores the exit status in *out_exit_code (128 + signal number for a
 * signal-terminated child); returns -1 when the child could not be
 * started, including an execvp failure such as `path` not found (unlike
 * lyric_process_run, which reports that as exit code 127). */
int32_t lyric_process_run_inherited(const char* path, LyricList* args,
                                    int32_t* out_exit_code);

/* The errno that made the most recent lyric_process_run_inherited or
 * lyric_process_piped_spawn call on this thread fail to start its child
 * (the child's execvp errno for a missing executable), or 0 when unknown.
 * Only meaningful right after such a failure. */
int32_t lyric_process_last_spawn_errno(void);

/* strerror's text for errno `e` as a fresh rc=1 LyricString
 * (thread-safe). */
LyricString* lyric_process_errno_message(int32_t e);

/* Nonblocking capture op (the async process leaf, D-N-023): the same
 * fork/execvp capture as lyric_process_run, driven by repeated
 * nonblocking pumps instead of one blocking drain, so a coroutine can
 * park itself between pumps.  Lifecycle: start -> pump until it
 * returns 1 (or kill on timeout, after which the op is done) ->
 * exit_code/stdout/stderr accessors -> free.  The handle is a raw
 * malloc'd struct, not ARC-managed.  start never returns NULL: a
 * pipe/fork failure yields a done op with spawn_failed set (an execvp
 * failure in the child is exit code 127, matching lyric_process_run).
 * The op copies `stdin_content` (NULL or empty = none) and pump
 * flushes it to the child nonblockingly before draining output,
 * closing the write end at EOF-of-content (or dropping the rest on
 * EPIPE).  The stdout/stderr accessors return fresh rc=1
 * LyricStrings.  kill sends SIGKILL to the child's whole process
 * group (D-N-025), drains what already arrived, and reaps; it returns
 * 1 when the kill terminated the child and 0 when the child had
 * already exited (its real exit status is preserved — the caller must
 * not report a timeout then, #5107). */
void* lyric_process_start(const char* path, LyricList* args, LyricString* stdin_content);
int32_t lyric_process_spawn_failed(void* op);
int32_t lyric_process_pump(void* op);
int32_t lyric_process_kill(void* op);
int32_t lyric_process_exit_code(void* op);
LyricString* lyric_process_stdout(void* op);
LyricString* lyric_process_stderr(void* op);
void lyric_process_free(void* op);

/* ── Long-lived piped child stdio (issue #6142) ────────────────────────
 *
 * A HELD handle for a child whose stdin/stdout a caller writes/reads on
 * repeatedly across the child's whole lifetime -- as opposed to
 * lyric_process_run/lyric_process_start's "capture everything, then
 * reap" model. Only stdin and stdout are piped; stderr is left
 * INHERITED from this process (matches the dotnet/JVM kernel twins'
 * documented contract, `_kernel/process_piped_host.l`'s own module
 * header) -- capturing-but-never-draining stderr here would risk the
 * child blocking on a full OS pipe buffer the moment it logged enough.
 * Both pipe fds are BLOCKING (unlike the batch ops above): a caller
 * holds this handle across many separate top-level calls with no single
 * loop driving both directions at once, the same model
 * lyric_sock_read/lyric_sock_write already use for a TCP connection.
 *
 * Lifecycle: spawn (NULL when the child could not be started: a
 * pipe/fork failure, or an execvp failure such as `path` not found,
 * reported back over a CLOEXEC pipe; no handle exists to free in that
 * case) -> read_line/write_line/is_alive any
 * number of times in any order -> close (does not itself wait for or
 * kill the child) or kill/wait_exit first if the caller needs the child
 * gone. read_line blocks until a complete '\n'-terminated line is
 * available (a '\r' immediately before it is stripped, matching .NET's
 * `StreamReader.ReadLine()`), the child closes stdout (a final buffered
 * partial line is returned once more, then this reports "no more lines"
 * every subsequent call), or a hard read error occurs. write_line
 * blocks until the whole line + a trailing '\n' is accepted by the
 * pipe, returning 0, -2 if stdin was already closed, or -1 if the write
 * failed (broken pipe). is_alive/wait_exit/exit_code share one WNOHANG-then-blocking
 * reap state (cached once observed, since a second waitpid on an
 * already-reaped pid fails with ECHILD). */
void* lyric_process_piped_spawn(const char* path, LyricList* args);
int32_t lyric_process_piped_read_line(void* p, LyricString** out_line);
/* read_line bounded by `timeout_ms` (negative: no bound): 1 line, 0 end of
 * stream, 2 timed out with any partial line kept buffered (issue #7451). */
int32_t lyric_process_piped_read_line_within(void* p, LyricString** out_line, int32_t timeout_ms);
int32_t lyric_process_piped_write_line(void* p, LyricString* line);
/* Byte-level stdout read bounded by `timeout_ms` (negative: no bound).
 * *status: 1 the returned list holds at least one byte, 0 end of stream,
 * 2 timed out (the list is empty unless *status is 1). Bytes a line read
 * already buffered are returned first, so line and byte reads may be mixed
 * on one handle without losing or reordering anything. */
LyricList* lyric_process_piped_read_bytes_within(void* p, int32_t timeout_ms, int32_t* status);
/* Writes `data` to stdin exactly as given (no newline appended), blocking
 * until all of it is accepted: 0, -2 stdin already closed, -1 failed. */
int32_t lyric_process_piped_write_bytes(void* p, LyricList* data);
int32_t lyric_process_piped_is_alive(void* p);
int32_t lyric_process_piped_kill(void* p);
int32_t lyric_process_piped_wait_exit(void* p, int32_t timeout_ms);
int32_t lyric_process_piped_exit_code(void* p);
int32_t lyric_process_piped_close_stdin(void* p);
void lyric_process_piped_close(void* p);

/* ── TCP sockets + TLS transport (lyric_tls.c) ─────────────────────────
 *
 * The native-target transport seam for the sans-IO `Std.HttpEngine`
 * (docs/61 §7, D128 decision 10; epic #5874 phase 5, issue #5890).  Two
 * layers: a blocking POSIX socket transport (`lyric_sock_*`) and a narrow
 * TLS seam (`lyric_tls_*`) over OpenSSL 3.x.
 *
 * OpenSSL is loaded DYNAMICALLY at runtime with dlopen/dlsym on first use
 * (see lyric_tls.c) — lyric_rt.a carries NO link-time dependency on
 * libssl/libcrypto, so a native binary that never opens a TLS connection
 * never loads OpenSSL, and the whole seam can be re-pointed at mbedTLS for
 * static/musl builds by swapping lyric_tls.c alone, without touching any
 * Lyric code (the swappable-seam intent of D128 decision 10).  Target the
 * OpenSSL 3.x ABI only.
 *
 * All handles here are RAW malloc'd resources (the lyric_process_* op
 * discipline), NOT ARC objects: a `void*` TLS context / connection is
 * released with its explicit `lyric_tls_ctx_free` / `lyric_tls_free`, and a
 * socket fd with `lyric_sock_close`.  The `_kernel_native/` Lyric twin wraps
 * each in an opaque type whose destructor calls the matching free, which is
 * where the ARC-managed-resource lifetime (docs/61 §7 item 4) is realised.
 *
 * Diagnostics: on a NULL/-1 failure the seam records a thread-local message
 * (OpenSSL's error string, or a strerror for a socket failure) retrievable
 * with `lyric_tls_last_error` — so the Lyric twin can surface a typed
 * `TcpError`/`TlsHandshakeFailed` carrying a real reason, never an opaque
 * boolean.
 */

/* ── Plain TCP sockets (POSIX; always available, no OpenSSL) ─────────── */

/* Dial a blocking TCP connection to `host`:`port`.  `host` may be an IP
 * literal or a DNS name (getaddrinfo resolves it, trying each address in
 * turn).  Returns the connected fd, or -1 on failure (last_error set). */
int32_t lyric_sock_connect(const char* host, int32_t port);

/* Bind + listen a TCP socket on `ip`:`port` (`ip` an IP literal such as
 * "127.0.0.1" / "0.0.0.0" / "::"; not a DNS name).  SO_REUSEADDR is set.
 * A `port` of 0 binds an ephemeral port (read it back with
 * `lyric_sock_local_port`).  Returns the listening fd, or -1 (last_error
 * set). */
int32_t lyric_sock_listen(const char* ip, int32_t port, int32_t backlog);

/* The local port a socket is bound to (getsockname), or -1 on failure.
 * Used to recover the kernel-assigned port after an ephemeral bind. */
int32_t lyric_sock_local_port(int32_t fd);

/* Block until a client connects to the listening `listen_fd`; returns the
 * accepted connection fd, or -1 (last_error set).  Retries internally on
 * EINTR (never surfaced to the caller).  On any OTHER failure, the errno is
 * captured thread-locally for `lyric_sock_accept_errno`/
 * `lyric_sock_accept_error_class` below (issue #6805) -- callers that used to
 * treat every failure here as fatal for the whole listener now have enough
 * information to retry a merely transient one instead. */
int32_t lyric_sock_accept(int32_t listen_fd);

/* The raw `errno` from the most recent `lyric_sock_accept` failure on this
 * thread (issue #6805). Diagnostic detail alongside `lyric_tls_last_error*`'s
 * human-readable message; `lyric_sock_accept_error_class` below is what a
 * caller should actually branch on (raw errno values are platform-specific,
 * e.g. ECONNABORTED differs between Linux and macOS). */
int32_t lyric_sock_accept_errno(void);

/* Classifies the most recent `lyric_sock_accept` failure (issue #6805),
 * using the REAL platform's <errno.h> macros so the classification is
 * correct on every POSIX target this project builds for, not just Linux:
 *   0 -> fatal: the listening socket itself is gone (the intentional
 *        `Std.TcpHost.hostStopListener` shutdown()+close() path yields
 *        EINVAL on Linux for a blocked accept(), per that function's own
 *        doc comment; a genuine unexpected socket fault falls here too) --
 *        the caller's accept loop should end.
 *   1 -> transient: an already-pending network error on the new connection
 *        that Linux's accept(2) documents passing through (ECONNABORTED and
 *        the handful of related codes accept(2) recommends treating like
 *        EAGAIN) -- POSIX says a portable server should just retry
 *        immediately; this error has nothing to do with the LISTENING
 *        socket's own health.
 *   2 -> overloaded: EMFILE/ENFILE (the process- or system-wide open-file
 *        table is full) -- also not the listener's fault, but retrying
 *        immediately would spin-loop burning CPU while every accept() call
 *        fails the same way, so the caller should back off briefly first. */
int32_t lyric_sock_accept_error_class(void);

/* ── Portable accept() interrupt (issue #6806) ─────────────────────────
 *
 * `lyric_sock_accept` above blocks in accept(2) with no portable way to
 * wake it from another thread: closing the listening fd from elsewhere
 * races the accepting thread's own fd table, and shutdown(2) on a
 * LISTENING socket only unblocks a concurrent accept() on Linux (it
 * returns ENOTCONN and does nothing on macOS/BSD).  These three
 * functions implement the standard self-pipe trick instead: a private
 * pipe(2) multiplexed with the listening socket via poll(2), so a
 * "wake up" is an ordinary byte write any thread can perform, portable
 * to every POSIX target this project builds for.
 */

/* Create a private, non-blocking, close-on-exec pipe for use with
 * `lyric_sock_accept_interruptible` below.  Writes the read end to
 * `*read_fd_out` and the write end to `*write_fd_out`.  Returns 0 on
 * success, -1 on failure (last_error set; neither fd is valid). */
int32_t lyric_sock_wake_pipe_new(int32_t* read_fd_out, int32_t* write_fd_out);

/* Wake every `lyric_sock_accept_interruptible` call currently blocked on
 * the read end of this pipe.  Safe to call from any thread, safe to call
 * more than once (a full pipe buffer is treated as "already signaled",
 * not a failure).  Returns 0 on success, -1 on a genuine write failure. */
int32_t lyric_sock_wake_pipe_signal(int32_t write_fd);

/* Stops a listening socket accepting without releasing its descriptor number:
 * new connections are refused from the moment this returns (Linux; elsewhere
 * once no thread is inside accept/poll on it) and the descriptor refers to an
 * unconnected socket, so a thread that still polls or accepts on it fails
 * instead of reaching a descriptor another thread opened and reused.  Release
 * the number with `lyric_sock_close` once the accept threads are gone.  On
 * Windows a socket handle cannot be replaced, so a listener's descriptor is
 * an id (not the handle) and refusing closes the socket behind it (#9348).
 * Returns 0, or -1 with last_error set. */
int32_t lyric_sock_listener_refuse(int32_t listen_fd);

/* Like `lyric_sock_accept(listen_fd)`, but also polls `wake_read_fd` (the
 * read end of a `lyric_sock_wake_pipe_new` pipe) and returns -2 — a
 * sentinel distinct from -1 — the instant that pipe becomes readable,
 * WITHOUT calling accept() at all.  The caller (`lyric_sock_close`s the
 * listening socket separately; this function never closes anything) is
 * expected to treat -2 as "stop was requested", not as a socket error:
 * `lyric_sock_accept_errno`/`lyric_sock_accept_error_class` are reset to
 * 0 ("fatal: caller's accept loop should end") on this path, matching
 * the existing convention for an unblocked accept() the caller intended.
 * Retries internally on EINTR, exactly like `lyric_sock_accept`. */
int32_t lyric_sock_accept_interruptible(int32_t listen_fd, int32_t wake_read_fd);

/* Bound every later blocking read and write on `fd` to `timeout_ms`
 * milliseconds (SO_RCVTIMEO + SO_SNDTIMEO); 0 removes the limit.  A read or
 * write that times out fails with -1 ("timed out" in last_error), including
 * the TLS handshake and record I/O layered over the fd.  Returns 0, or -1
 * (last_error set) when `timeout_ms` is negative or setsockopt fails. */
int32_t lyric_sock_set_timeouts(int32_t fd, int32_t timeout_ms);

/* Read up to `n` bytes into `buf`, blocking until at least one arrives.
 * Returns the count read, 0 on a clean peer close (EOF), or -1 on error.
 * Retries on EINTR. */
int64_t lyric_sock_read(int32_t fd, uint8_t* buf, int64_t n);

/* Write ALL `n` bytes of `buf` (looping over partial writes, retrying on
 * EINTR).  Returns `n` on success, or -1 on error. */
int64_t lyric_sock_write(int32_t fd, const uint8_t* buf, int64_t n);

/* close(2) the fd.  Returns 0 on success, -1 on failure.  No-op on a
 * negative fd. */
int32_t lyric_sock_close(int32_t fd);
/* shutdown(2) of a connected socket (`how` 2 = both directions): 0, or -1. */
int32_t lyric_sock_shutdown(int32_t fd, int32_t how);

/* The peer's address of a connected socket as "ip:port" ("[ip]:port" for
 * IPv6), or "" when it cannot be determined (closed fd, unsupported family).
 * Best effort, for diagnostics. */
LyricString* lyric_sock_peer_string(int32_t fd);

/* LyricList[Byte] bridging for `Std.TcpHost`'s `hostRead`/`hostWrite`
 * (issue #6103 item C): one 64-bit slot per byte, scalar elements
 * (D-N-015 -- slice[Byte]/List[Byte] share this representation on
 * native). `*_read_bytes` follows the file kernel's return-plus-ok-flag
 * protocol (`lyric_file_read_bytes`); `*_write_bytes` takes the already-
 * built LyricList* directly -- the Lyric-side `extern func` declares this
 * parameter as `slice[Byte]` directly (the same shape
 * `_kernel_native/file_host.l`'s `rtWriteBytes(data: List[Byte], ...)`
 * already uses), so no Lyric-side byte marshaling is needed either way. */
/* Non-blocking forms for the async I/O reactor (#8494), the socket leaves an
 * `async func` uses with lyric_async_wait_fd.  lyric_sock_try_accept returns
 * the accepted descriptor, -2 when no connection is pending, or -1 on error
 * (accept errno and class recorded as for lyric_sock_accept).
 * lyric_sock_try_read_bytes sets *status to 1 with the bytes read (empty at end
 * of stream), 2 when nothing is available yet, 0 on error.
 * lyric_sock_try_write_bytes writes what it can of the bytes from `offset` on:
 * the count, -2 when the send buffer is full, -1 on error.  On macOS, where
 * send(MSG_DONTWAIT) still waits on a full buffer, one attempt carries at most
 * SO_SNDLOWAT bytes ("Sends that never wait for room" in lyric_tls.c).
 * lyric_sock_io_timeout_ms is the receive timeout lyric_sock_set_timeouts set,
 * or -1 for none. */
int32_t lyric_sock_try_accept(int32_t listen_fd);
LyricList* lyric_sock_try_read_bytes(int32_t fd, int64_t max_bytes, int32_t* status);
/* The most bytes one lyric_sock_try_write_bytes attempt copies and sends, so a
 * large write that the peer drains slowly costs linear, not quadratic, copying. */
#define LYRIC_SOCK_TRY_WRITE_CHUNK 65536
int64_t lyric_sock_try_write_bytes(int32_t fd, void* bytes_list, int64_t offset);
int32_t lyric_sock_io_timeout_ms(int32_t fd);
LyricList* lyric_sock_read_bytes(int32_t fd, int64_t max_bytes, int32_t* ok);
int64_t lyric_sock_write_bytes(int32_t fd, void* bytes_list);

/* ── Bounded operations (#9090) ────────────────────────────────────────
 *
 * The functions above block until the socket is ready or its
 * SO_RCVTIMEO/SO_SNDTIMEO passes.  The `*_bounded` forms take the two limits a
 * request has instead: `deadline_ns`, an absolute lyric_monotonic_nanos()
 * instant after which the operation gives up (0: no deadline), and `wake_fd`,
 * the read end of a lyric_sock_wake_pipe_new pipe whose becoming readable
 * abandons the operation at once (-1: none).  Each reports one of:
 *
 *   LYRIC_BOUNDED_OK           done
 *   LYRIC_BOUNDED_ERROR        failed (last_error set), as the unbounded form
 *   LYRIC_BOUNDED_DEADLINE     `deadline_ns` passed first; never reported
 *                              before lyric_monotonic_nanos() reaches it
 *   LYRIC_BOUNDED_INTERRUPTED  `wake_fd` became readable first
 *
 * last_error is set for the last two as well ("... timed out",
 * "... interrupted").  A connection on which an operation ended with
 * DEADLINE or INTERRUPTED may hold half a message: close it.  The socket is
 * in blocking mode before and after every call; a TLS operation switches it
 * to non-blocking for its own duration, so no other thread may use the same
 * connection meanwhile (a connection has one owner anyway). */
#define LYRIC_BOUNDED_ERROR       0
#define LYRIC_BOUNDED_OK          1
#define LYRIC_BOUNDED_DEADLINE    2
#define LYRIC_BOUNDED_INTERRUPTED 3

/* lyric_sock_connect within the limits, name resolution included (the lookup
 * of a name that is not an address literal runs on a helper thread, which is
 * left to finish on its own when the limit passes first).  Returns the
 * connected descriptor, -1 on error, -2 for LYRIC_BOUNDED_DEADLINE, -3 for
 * LYRIC_BOUNDED_INTERRUPTED. */
int32_t lyric_sock_connect_bounded(const char* host, int32_t port, int64_t deadline_ns, int32_t wake_fd);

/* lyric_sock_read_bytes within the limits: *status is a LYRIC_BOUNDED_* code,
 * and the list holds the bytes read only for LYRIC_BOUNDED_OK (empty at end of
 * stream). */
LyricList* lyric_sock_read_bytes_bounded(int32_t fd, int64_t max_bytes, int64_t deadline_ns, int32_t wake_fd,
                                         int32_t* status);

/* lyric_sock_write_bytes within the limits: a LYRIC_BOUNDED_* code.  Part of
 * the bytes may have been sent when it is not LYRIC_BOUNDED_OK. */
int32_t lyric_sock_write_bytes_bounded(int32_t fd, void* bytes_list, int64_t deadline_ns, int32_t wake_fd);

/* Cancellation wake-ups.  `key` identifies a cancellation source (the
 * address of the Lyric object); a registered `write_fd` (the write end of a
 * lyric_sock_wake_pipe_new pipe) is signalled by lyric_cancel_wake_signal(key),
 * which `Std.Task.cancelSource` calls, so an operation bounded by the pipe's
 * read end stops when its token is cancelled.  Unregister before closing the
 * pipe. */
void lyric_cancel_wake_register(void* key, int32_t write_fd);
void lyric_cancel_wake_unregister(void* key, int32_t write_fd);
void lyric_cancel_wake_signal(void* key);

/* ── TLS over OpenSSL 3.x (dlopen'd) ───────────────────────────────────
 *
 * `min_version` is 12 for TLS 1.2 (the floor) or 13 for TLS 1.3.  ALPN is
 * advertised/selected from a comma-separated wire-name list (`alpn_csv`,
 * e.g. "http/1.1" or "h2,http/1.1"); "" or NULL disables ALPN.  Every PEM
 * argument is a NUL-terminated PEM text block ("" / NULL = absent).
 */

/* 1 iff OpenSSL 3.x could be dlopen'd and every needed symbol resolved.
 * When 0, every `lyric_tls_*` constructor returns NULL with a last_error
 * naming the missing library — the Lyric twin turns that into a typed
 * "TLS unavailable" error rather than crashing. */
int32_t lyric_tls_available(void);

/* Build a CLIENT TLS context.  `ca_pem` "" / NULL uses the system default
 * verify paths (honoring SSL_CERT_FILE / SSL_CERT_DIR); a non-empty
 * `ca_pem` pins trust EXCLUSIVELY to that CA (the additive-vs-exclusive
 * distinction is a Lyric-layer concern — the seam takes exactly the trust
 * anchors it is given).  `min_version` is 12 for the TLS 1.2 floor or 13 to
 * pin TLS 1.3 (the `.withMinTlsVersion` client knob).  `insecure` != 0
 * disables certificate and hostname verification (the docs/61 §4 dual-key
 * policy override) — the ONLY way to turn verification off.  Returns a
 * context handle, or NULL (last_error set).  Free with `lyric_tls_ctx_free`. */
void* lyric_tls_client_new(const char* ca_pem, int32_t min_version, int32_t insecure);

/* ADDITIVE variant of `lyric_tls_client_new` (docs/61 §3.2
 * `withCaCertificate`, as opposed to `lyric_tls_client_new`'s own
 * non-empty-`ca_pem` case, which is EXCLUSIVE — see that function's doc
 * comment).  Loads the system default trust paths UNCONDITIONALLY (same as
 * an empty `ca_pem` on `lyric_tls_client_new`) and then adds `ca_pem` on
 * top of the same store — a chain valid against either set verifies.
 * `ca_pem` must be non-empty (NULL/"" fails with last_error set: there is
 * nothing to add). `min_version`/`insecure` behave identically to
 * `lyric_tls_client_new`. Returns a context handle, or NULL (last_error
 * set). Free with `lyric_tls_ctx_free`. */
void* lyric_tls_client_new_additive(const char* ca_pem, int32_t min_version, int32_t insecure);

/* Present a client certificate + key on `client_ctx` for mutual TLS.
 * `key_pem` must be an unencrypted PKCS#8 key ("BEGIN PRIVATE KEY").
 * Call it before the context's first `lyric_tls_client_connect`: the
 * connections share the context's credential, so a later call fails.
 * Returns 0 on success, -1 on a load / cert-key-mismatch failure or a call
 * after the first connection (last_error set). */
int32_t lyric_tls_client_set_identity(void* client_ctx, const char* cert_pem, const char* key_pem);

/* Perform the CLIENT handshake over the already-connected `fd`.  SNI and
 * RFC 6125 hostname verification are hard-wired on from `sni_host` unless
 * the context was built `insecure`.  FAILS CLOSED: a non-insecure context
 * with an empty `sni_host` (no name to verify) is REFUSED (NULL, last_error
 * set) rather than silently downgraded to chain-only validation.  `alpn_csv`
 * advertises ALPN protocols.  Returns a connection handle on a verified
 * handshake, or NULL (last_error set); the caller still owns `fd` and closes
 * it with `lyric_sock_close`.  Free the handle with `lyric_tls_free`. */
void* lyric_tls_client_connect(void* client_ctx, int32_t fd, const char* sni_host, const char* alpn_csv);

/* Build a SERVER TLS context from an identity (`cert_pem` + `key_pem`,
 * PKCS#8).  `client_ca_pem` non-empty enables client-certificate
 * verification against that CA; `require_client_cert` != 0 makes a client
 * certificate mandatory (mutual TLS).  `alpn_csv` is the server's ordered
 * ALPN preference list.  Returns a context handle, or NULL (last_error
 * set).  Free with `lyric_tls_ctx_free`. */
void* lyric_tls_server_new(const char* cert_pem, const char* key_pem,
                           int32_t min_version, const char* client_ca_pem,
                           int32_t require_client_cert, const char* alpn_csv);

/* Perform the SERVER handshake over an accepted `fd`.  Returns a connection
 * handle on success (including a satisfied mTLS requirement), or NULL
 * (last_error set) — e.g. a required client certificate absent or not
 * chaining to `client_ca_pem`.  The caller owns `fd`.  Free with
 * `lyric_tls_free`. */
void* lyric_tls_server_accept(void* server_ctx, int32_t fd);

/* A connection has one owner: its reads, writes, shutdown and free come
 * from one thread at a time, on both twins.
 *
 * Read up to `n` decrypted bytes.  Returns the count, 0 on a clean TLS
 * close (close_notify / EOF), or -1 on error, including a socket timeout
 * set with `lyric_sock_set_timeouts`.  Transparently drives any
 * renegotiation / WANT_READ retry loop. */
int64_t lyric_tls_read(void* conn, uint8_t* buf, int64_t n);

/* Encrypt and write ALL `n` bytes.  Returns `n`, or -1 on error. */
int64_t lyric_tls_write(void* conn, const uint8_t* buf, int64_t n);

/* TLS counterparts of lyric_sock_read_bytes/lyric_sock_write_bytes above
 * (same LyricList[Byte] bridging, issue #6103 item C). */
LyricList* lyric_tls_read_bytes(void* conn, int64_t max_bytes, int32_t* ok);
int64_t lyric_tls_write_bytes(void* conn, void* bytes_list);

/* The bounded forms (see "Bounded operations" above).  `fd` is the
 * connection's socket.  lyric_tls_client_connect_bounded returns the handle
 * with *status LYRIC_BOUNDED_OK, or NULL with another code;
 * lyric_tls_read_bytes_bounded and lyric_tls_write_bytes_bounded are the
 * counterparts of lyric_sock_read_bytes_bounded and
 * lyric_sock_write_bytes_bounded. */
void* lyric_tls_client_connect_bounded(void* client_ctx, int32_t fd, const char* sni_host, const char* alpn_csv,
                                       int64_t deadline_ns, int32_t wake_fd, int32_t* status);
LyricList* lyric_tls_read_bytes_bounded(void* conn, int32_t fd, int64_t max_bytes, int64_t deadline_ns,
                                        int32_t wake_fd, int32_t* status);
int32_t lyric_tls_write_bytes_bounded(void* conn, int32_t fd, void* bytes_list, int64_t deadline_ns,
                                      int32_t wake_fd);

/* The negotiated ALPN protocol wire name into `out` (NUL-terminated,
 * truncated to `out_cap`).  Returns its length, or 0 when no ALPN protocol
 * was negotiated. */
int32_t lyric_tls_alpn(void* conn, char* out, int32_t out_cap);

/* Send a TLS close_notify (best-effort).  Does not close the fd. */
void lyric_tls_shutdown(void* conn);

/* Free a connection handle (SSL_free).  Does NOT close the underlying fd —
 * the caller closes it with `lyric_sock_close`.  No-op on NULL. */
void lyric_tls_free(void* conn);

/* Free a client/server context handle (SSL_CTX_free + owned buffers).
 * No-op on NULL. */
void lyric_tls_ctx_free(void* ctx);

/* Copy the most recent seam error message for THIS thread into `out`
 * (NUL-terminated, truncated to `out_cap`); returns its length.  Empty
 * when no error has been recorded. */
int32_t lyric_tls_last_error(char* out, int32_t out_cap);

/* ── Standalone PEM validation (no socket/handshake involved) ──────────
 *
 * `Std.TlsHost`'s native twin (issue #6103 item B) needs to validate a
 * certificate / private key PEM block at LOAD time, matching the dotnet
 * and JVM twins' eager-validation contract — but the constructors above
 * only parse PEM as a side effect of building a full TLS context. These
 * three reuse the seam's internal read_cert/read_key/use_identity parse
 * path (no OpenSSL symbols beyond what lyric_tls_server_new already
 * resolves) to answer "is this well-formed" / "does this key match this
 * cert" without allocating a socket-facing context. Each returns 1 on
 * success, 0 on failure (lyric_tls_last_error set); a cert/key mismatch
 * (including same-algorithm) is detected via SSL_CTX_check_private_key,
 * the same primitive lyric_tls_server_new itself uses. */
int32_t lyric_tls_validate_cert_pem(const char* cert_pem);
int32_t lyric_tls_validate_key_pem(const char* key_pem);
int32_t lyric_tls_validate_identity_pem(const char* cert_pem, const char* key_pem);

/* ── LyricString-returning conveniences for the `_kernel_native/` twin ──
 *
 * `lyric_tls_last_error` / `lyric_tls_alpn` above are raw fixed-buffer C
 * APIs (the seam itself has no LyricString dependency — D128 decision
 * 10's "swappable seam" requires lyric_tls.c to link standalone). These
 * two hand back a genuine owned LyricString* (rc=1, via
 * lyric_string_from_literal) so the Lyric-level `extern func` declares
 * plain `String` as its return type with no manual buffer marshaling at
 * the call site — the same convenience lyric_process_stdout/_stderr
 * already establish for a fixed-buffer C result. */
LyricString* lyric_tls_last_error_string(void);
LyricString* lyric_tls_alpn_string(void* conn);

/* ── Trusted in-process plugins (docs/69 §10, D231; lyric_plugin.c) ──────
 *
 * A trusted native plugin is a shared library built with `--shape plugin`.
 * It holds no copy of this runtime: its lyric_rt references resolve against
 * the host executable, which a build reaching Std.PluginTrustedHost links
 * with this whole archive exported.  The library exports
 * `const char* lyric_plugin_abi_v1(void)` and `void* lyric_plugin_entry_v1(void)`.
 *
 * lyric_plugin_dl_open dlopen(3)s `path` with RTLD_NOW | RTLD_LOCAL and
 * returns the handle, or NULL with lyric_plugin_dl_error() describing the
 * failure (this thread's last one).  Nothing is ever dlclose(3)d: the
 * destructors of the plugin's objects are code inside the library.
 * lyric_plugin_dl_sym returns the address of `name`, or NULL.
 * lyric_plugin_call_text calls a `const char* (*)(void)` and copies its
 * result; lyric_plugin_call_entry calls a `void* (*)(void)` and returns its
 * owned result; lyric_plugin_text copies a NUL-terminated string.  On
 * Windows and wasm32 dl_open always fails with a message saying the platform
 * has no trusted native plugins. */
void* lyric_plugin_dl_open(const char* path);
LyricString* lyric_plugin_dl_error(void);
void* lyric_plugin_dl_sym(void* handle, const char* name);
LyricString* lyric_plugin_call_text(void* fn);
void* lyric_plugin_call_entry(void* fn);
LyricString* lyric_plugin_text(const char* text);

#ifdef __cplusplus
}
#endif

#endif /* LYRIC_RT_H */
