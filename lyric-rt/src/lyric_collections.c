/* lyric_collections.c — List and Map kernels (D-N-012).
 *
 * Both containers store elements/values in 64-bit slots.  Scalars are
 * widened to 64 bits by the codegen; reference elements are ARC
 * pointers that the container retains on insert and releases on
 * removal / overwrite / destruction (ARC Rules 2, 3, 7).
 *
 * The Map is open-addressing with linear probing.  String keys hash via
 * SipHash-2-4 over the UTF-8 data (keyed with a fixed key: hashing here
 * is for distribution, not DoS resistance — Lyric maps are in-process
 * only); integer keys use Fibonacci multiplicative hashing.
 */
/* Panics here are raised with no lock held: they may recover in a guarded call. */
#define LYRIC_PANIC_RECOVERABLE
#include "lyric_rt.h"

#include <stdlib.h>
#include <string.h>

/* Tri-state element-ownership dispatch shared by List and Map (#5545):
 * 0 = scalar (no-op), 1 = strong ref (lyric_retain/lyric_release),
 * 2 = weak ref (lyric_weak_retain/lyric_weak_release) — a weak element
 * must never keep its target strongly alive. */
static void elem_retain(int32_t flag, int64_t val) {
    if (flag == 1) {
        lyric_retain((void*)(intptr_t)val);
    } else if (flag == 2) {
        lyric_weak_retain((void*)(intptr_t)val);
    }
}

static void elem_release(int32_t flag, int64_t val) {
    if (flag == 1) {
        lyric_release((void*)(intptr_t)val);
    } else if (flag == 2) {
        lyric_weak_release((void*)(intptr_t)val);
    }
}

/* ── List ──────────────────────────────────────────────────────────── */

void lyric_list_dtor(void* obj) {
    LyricList* l = (LyricList*)obj;
    if (l->elems_are_refs) {
        for (int64_t i = 0; i < l->len; i++) {
            elem_release(l->elems_are_refs, l->data[i]);
        }
    }
    free(l->data);
}

LyricList* lyric_list_new(int32_t elems_are_refs) {
    LyricList* l = (LyricList*)lyric_alloc(sizeof(LyricList));
    atomic_store_explicit(&l->rc, 1, memory_order_relaxed);
    atomic_store_explicit(&l->weak, 1, memory_order_relaxed);
    l->dtor = lyric_list_dtor;
    l->data = 0;
    l->len = 0;
    l->cap = 0;
    l->elems_are_refs = elems_are_refs;
    return l;
}

static void list_grow(LyricList* l, int64_t need) {
    if (need < 0) {
        lyric_panic_msg("list capacity overflow", "lyric_collections.c", __LINE__);
    }
    if (need <= l->cap) return;
    int64_t cap = l->cap < 8 ? 8 : l->cap;
    while (cap < need) {
        if (cap > INT64_MAX / 2) {
            cap = need;
            break;
        }
        cap *= 2;
    }
    if ((uint64_t)cap > (SIZE_MAX / 2) / sizeof(int64_t)) {
        lyric_panic_msg("list capacity overflow", "lyric_collections.c", __LINE__);
    }
    int64_t* data = (int64_t*)lyric_alloc((uint64_t)cap * sizeof(int64_t));
    if (l->len > 0) memcpy(data, l->data, (size_t)l->len * sizeof(int64_t));
    free(l->data);
    l->data = data;
    l->cap = cap;
}

/* Append `n` slots from `src` in one grow and one memcpy, retaining each
 * element first when the list owns references (#7282). */
static void list_push_range(LyricList* list, const int64_t* src, int64_t n) {
    if (n <= 0) return;
    if (n > INT64_MAX - list->len) {
        lyric_panic_msg("list length overflow", "lyric_collections.c", __LINE__);
    }
    list_grow(list, list->len + n);
    if (list->elems_are_refs) {
        for (int64_t i = 0; i < n; i++) elem_retain(list->elems_are_refs, src[i]);
    }
    memcpy(&list->data[list->len], src, (size_t)n * sizeof(int64_t));
    list->len += n;
}

/* Append every element of `src` to `dst` in one grow and one memcpy
 * (retaining ref elements when `dst` owns references).  Backs the native
 * HTTP server's request-body accumulation, which otherwise pushed one
 * byte per runtime call (#7269). */
void lyric_list_append_all(LyricList* dst, LyricList* src) {
    if (src == dst) {
        int64_t n = src->len;
        list_grow(dst, dst->len + n);
        list_push_range(dst, dst->data, n);
        return;
    }
    list_push_range(dst, src->data, src->len);
}

LyricList* lyric_list_from_bytes(const uint8_t* data, int64_t len) {
    LyricList* out = lyric_list_new(0);
    if (len <= 0) return out;
    list_grow(out, len);
    for (int64_t i = 0; i < len; i++) out->data[i] = (int64_t)data[i];
    out->len = len;
    return out;
}

void lyric_list_push(LyricList* list, int64_t val) {
    list_grow(list, list->len + 1);
    elem_retain(list->elems_are_refs, val);
    list->data[list->len] = val;
    list->len++;
}

/* Insert `val` before position `idx` (0 ..= len), shifting later elements up
 * by one: `xs.add(index, item)`.  Panics when `idx` is outside 0 ..= len,
 * leaving the list unchanged. */
void lyric_list_insert(LyricList* list, int64_t idx, int64_t val) {
    if (idx < 0 || idx > list->len) {
        lyric_panic_msg("list index out of bounds", "lyric_collections.c", __LINE__);
    }
    list_grow(list, list->len + 1);
    elem_retain(list->elems_are_refs, val);
    memmove(&list->data[idx + 1], &list->data[idx],
            (size_t)(list->len - idx) * sizeof(int64_t));
    list->data[idx] = val;
    list->len++;
}

int64_t lyric_list_get(LyricList* list, int64_t idx) {
    if (idx < 0 || idx >= list->len) {
        lyric_panic_msg("list index out of bounds", "lyric_collections.c", __LINE__);
    }
    return list->data[idx];
}

void lyric_list_set(LyricList* list, int64_t idx, int64_t val) {
    if (idx < 0 || idx >= list->len) {
        lyric_panic_msg("list index out of bounds", "lyric_collections.c", __LINE__);
    }
    if (list->elems_are_refs) {
        elem_retain(list->elems_are_refs, val);
        elem_release(list->elems_are_refs, list->data[idx]);
    }
    list->data[idx] = val;
}

void lyric_list_remove_at(LyricList* list, int64_t idx) {
    if (idx < 0 || idx >= list->len) {
        lyric_panic_msg("list index out of bounds", "lyric_collections.c", __LINE__);
    }
    if (list->elems_are_refs) elem_release(list->elems_are_refs, list->data[idx]);
    memmove(&list->data[idx], &list->data[idx + 1],
            (size_t)(list->len - idx - 1) * sizeof(int64_t));
    list->len--;
}

int64_t lyric_list_len(LyricList* list) {
    return list->len;
}

void lyric_list_clear(LyricList* list) {
    if (list->elems_are_refs) {
        for (int64_t i = 0; i < list->len; i++) {
            elem_release(list->elems_are_refs, list->data[i]);
        }
    }
    list->len = 0;
}

LyricList* lyric_list_copy(LyricList* src) {
    /* Defensive: the codegen only calls this on a live list (toArray /
     * slice bridging), but guard NULL rather than deref it — return a
     * fresh empty scalar list so a stray NULL degrades to "empty copy"
     * instead of a crash (#4851). */
    if (!src) return lyric_list_new(0);
    LyricList* out = lyric_list_new(src->elems_are_refs);
    list_push_range(out, src->data, src->len); /* retains ref elements */
    return out;
}

/* ── Buffer (D185) ─────────────────────────────────────────────────── */

_Static_assert(offsetof(LyricBuffer, len) == 2 * sizeof(int64_t),
               "len must follow the 16-byte header on every target");
_Static_assert(offsetof(LyricBuffer, data) == 4 * sizeof(int64_t),
               "data must start 32 bytes in, where the codegen's [0 x T] member lands");

LyricBuffer* lyric_buffer_new(int64_t len, int64_t elem_size) {
    if (len < 0) {
        lyric_panic_msg("buffer length must not be negative", "lyric_collections.c", __LINE__);
    }
    if (elem_size < 0 || (elem_size != 0 && len > (INT64_MAX - (int64_t)sizeof(LyricBuffer)) / elem_size)) {
        lyric_panic_msg("buffer is too large", "lyric_collections.c", __LINE__);
    }
    uint64_t bytes = (uint64_t)len * (uint64_t)elem_size;
    LyricBuffer* b = (LyricBuffer*)lyric_alloc(sizeof(LyricBuffer) + bytes);
    atomic_store_explicit(&b->rc, 1, memory_order_relaxed);
    atomic_store_explicit(&b->weak, 1, memory_order_relaxed);
    b->dtor = 0;
    b->len = len;
    b->elem_size = elem_size;
    if (bytes > 0) memset(b->data, 0, bytes);
    return b;
}

LyricBuffer* lyric_buffer_copy(LyricBuffer* src) {
    if (!src) return 0;
    LyricBuffer* out = lyric_buffer_new(src->len, src->elem_size);
    if (src->len > 0 && src->elem_size > 0) {
        memcpy(out->data, src->data, (size_t)src->len * (size_t)src->elem_size);
    }
    return out;
}

/* Threading: the `rc == 1` test is sound only if every other reference to `b`
 * was taken (its retain happened-before this call) by a thread that has since
 * synchronised with the caller.  That is the ordinary ARC contract for a value
 * handed between threads, and what the scheduler guarantees when it moves a
 * task; a buffer another thread may still be retaining concurrently must not be
 * written through its unsynchronised place. */
LyricBuffer* lyric_buffer_unique(LyricBuffer* b) {
    if (!b) return 0;
    if (atomic_load_explicit(&b->rc, memory_order_acquire) == 1) {
        lyric_retain(b);
        return b;
    }
    return lyric_buffer_copy(b);
}

/* `List[T].slice(start, stop)` / `slice[T].slice(start, stop)` (#6104):
 * a fresh half-open [start, stop) sub-copy. Bounds contract and panic
 * message match the MSIL/JVM twins (Msil.Codegen's lowerSliceSliceMsil)
 * for cross-target parity. */
LyricList* lyric_list_slice(LyricList* src, int64_t start, int64_t stop) {
    if (start < 0 || stop < start || stop > src->len) {
        lyric_panic_msg("slice(start, end) requires 0 <= start <= end <= length", "lyric_collections.c", __LINE__);
    }
    LyricList* out = lyric_list_new(src->elems_are_refs);
    list_push_range(out, src->data + start, stop - start);
    return out;
}

/* `List[T].concat(other)` / `slice[T].concat(other)` (#6104): a fresh
 * list holding every element of `a` followed by every element of `b`.
 * Never mutates either input. */
LyricList* lyric_list_concat(LyricList* a, LyricList* b) {
    LyricList* out = lyric_list_new(a->elems_are_refs);
    list_grow(out, a->len + b->len);
    list_push_range(out, a->data, a->len);
    list_push_range(out, b->data, b->len);
    return out;
}

/* `List[T].append(x)` / `slice[T].append(x)` (#6104): a fresh copy of
 * `src` with `val` appended. Never mutates `src` (unlike `.add`/`.push`). */
LyricList* lyric_list_append(LyricList* src, int64_t val) {
    if (!src) {
        LyricList* empty = lyric_list_new(0);
        lyric_list_push(empty, val);
        return empty;
    }
    LyricList* out = lyric_list_new(src->elems_are_refs);
    list_grow(out, src->len + 1);
    list_push_range(out, src->data, src->len);
    lyric_list_push(out, val);
    return out;
}

/* ── SipHash-2-4 ───────────────────────────────────────────────────── */

#define SIP_ROTL(x, b) (uint64_t)(((x) << (b)) | ((x) >> (64 - (b))))
#define SIP_ROUND()          \
    do {                     \
        v0 += v1;            \
        v1 = SIP_ROTL(v1, 13); \
        v1 ^= v0;            \
        v0 = SIP_ROTL(v0, 32); \
        v2 += v3;            \
        v3 = SIP_ROTL(v3, 16); \
        v3 ^= v2;            \
        v0 += v3;            \
        v3 = SIP_ROTL(v3, 21); \
        v3 ^= v0;            \
        v2 += v1;            \
        v1 = SIP_ROTL(v1, 17); \
        v1 ^= v2;            \
        v2 = SIP_ROTL(v2, 32); \
    } while (0)

static uint64_t siphash24(const uint8_t* data, uint64_t len) {
    /* Fixed key: in-process hash distribution only. */
    const uint64_t k0 = 0x0706050403020100ULL;
    const uint64_t k1 = 0x0f0e0d0c0b0a0908ULL;
    uint64_t v0 = 0x736f6d6570736575ULL ^ k0;
    uint64_t v1 = 0x646f72616e646f6dULL ^ k1;
    uint64_t v2 = 0x6c7967656e657261ULL ^ k0;
    uint64_t v3 = 0x7465646279746573ULL ^ k1;
    uint64_t b = len << 56;
    const uint8_t* end = data + (len - (len % 8));
    for (; data != end; data += 8) {
        uint64_t m;
        memcpy(&m, data, 8);
        v3 ^= m;
        SIP_ROUND();
        SIP_ROUND();
        v0 ^= m;
    }
    switch (len % 8) {
        case 7: b |= (uint64_t)data[6] << 48; /* fallthrough */
        case 6: b |= (uint64_t)data[5] << 40; /* fallthrough */
        case 5: b |= (uint64_t)data[4] << 32; /* fallthrough */
        case 4: b |= (uint64_t)data[3] << 24; /* fallthrough */
        case 3: b |= (uint64_t)data[2] << 16; /* fallthrough */
        case 2: b |= (uint64_t)data[1] << 8;  /* fallthrough */
        case 1: b |= (uint64_t)data[0];       /* fallthrough */
        case 0: break;
    }
    v3 ^= b;
    SIP_ROUND();
    SIP_ROUND();
    v0 ^= b;
    v2 ^= 0xff;
    SIP_ROUND();
    SIP_ROUND();
    SIP_ROUND();
    SIP_ROUND();
    return v0 ^ v1 ^ v2 ^ v3;
}

/* ── Map ───────────────────────────────────────────────────────────── */

typedef struct {
    int64_t key;
    int64_t val;
    uint8_t state; /* 0 = empty, 1 = occupied, 2 = tombstone */
} LyricMapSlot;

struct LyricMap {
    _Atomic int32_t rc;
    _Atomic int32_t weak;
    void (*dtor)(void*);
    LyricMapSlot*   slots;
    int64_t         cap;   /* power of two */
    int64_t         len;   /* occupied slots */
    int64_t         used;  /* occupied + tombstones */
    int32_t         keys_are_strings;
    int32_t         vals_are_refs;
    /* Structured-key maps (#8167): when set, keys are ARC objects hashed and
     * compared by these functions (strong refs, like string keys). */
    uint64_t      (*key_hash)(int64_t key);
    int32_t       (*key_eq)(int64_t a, int64_t b);
};

#define MAP_MIN_CAP 16

uint64_t lyric_hash_mix(uint64_t h, uint64_t x) {
    h = (h * 31ULL + x) * 0x9E3779B97F4A7C15ULL;
    return h ^ (h >> 32);
}

uint64_t lyric_string_hash(LyricString* s) {
    return siphash24(LYRIC_STRING_DATA(s), (uint64_t)s->len);
}

/* D172: both zeros hash alike and every NaN does, matching the relation's
 * equality for a Float/Double leaf. */
uint64_t lyric_hash_double(double v) {
    if (v == 0.0) return 0;
    if (v != v) return 0x7FF8000000000000ULL;
    uint64_t bits;
    memcpy(&bits, &v, sizeof bits);
    return bits;
}

uint64_t lyric_hash_float(float v) {
    if (v == 0.0f) return 0;
    if (v != v) return 0x7FC00000ULL;
    uint32_t bits;
    memcpy(&bits, &v, sizeof bits);
    return bits;
}

static uint64_t map_hash(LyricMap* m, int64_t key) {
    if (m->key_hash) {
        uint64_t h = m->key_hash(key) * 0x9E3779B97F4A7C15ULL;
        return h ^ (h >> 29);
    }
    if (m->keys_are_strings) {
        LyricString* s = (LyricString*)(intptr_t)key;
        return siphash24(LYRIC_STRING_DATA(s), (uint64_t)s->len);
    }
    /* Fibonacci multiplicative hash. */
    return (uint64_t)key * 0x9E3779B97F4A7C15ULL;
}

static int32_t map_key_eq(LyricMap* m, int64_t a, int64_t b) {
    if (m->key_eq) return m->key_eq(a, b);
    if (m->keys_are_strings) {
        return lyric_string_eq((LyricString*)(intptr_t)a, (LyricString*)(intptr_t)b);
    }
    return a == b;
}

void lyric_map_dtor(void* obj) {
    LyricMap* m = (LyricMap*)obj;
    for (int64_t i = 0; i < m->cap; i++) {
        if (m->slots[i].state == 1) {
            if (m->keys_are_strings) lyric_release((void*)(intptr_t)m->slots[i].key);
            elem_release(m->vals_are_refs, m->slots[i].val);
        }
    }
    free(m->slots);
}

LyricMap* lyric_map_new(int32_t keys_are_strings, int32_t vals_are_refs) {
    LyricMap* m = (LyricMap*)lyric_alloc(sizeof(LyricMap));
    atomic_store_explicit(&m->rc, 1, memory_order_relaxed);
    atomic_store_explicit(&m->weak, 1, memory_order_relaxed);
    m->dtor = lyric_map_dtor;
    m->slots = 0;
    m->cap = 0;
    m->len = 0;
    m->used = 0;
    m->keys_are_strings = keys_are_strings;
    m->vals_are_refs = vals_are_refs;
    m->key_hash = 0;
    m->key_eq = 0;
    return m;
}

LyricMap* lyric_map_new_custom(int32_t vals_are_refs, uint64_t (*key_hash)(int64_t), int32_t (*key_eq)(int64_t, int64_t)) {
    LyricMap* m = lyric_map_new(1, vals_are_refs);
    m->key_hash = key_hash;
    m->key_eq = key_eq;
    return m;
}

LyricMap* lyric_map_new_scalar_custom(int32_t vals_are_refs, uint64_t (*key_hash)(int64_t), int32_t (*key_eq)(int64_t, int64_t)) {
    LyricMap* m = lyric_map_new(0, vals_are_refs);
    m->key_hash = key_hash;
    m->key_eq = key_eq;
    return m;
}

static void map_rehash(LyricMap* m, int64_t newCap) {
    LyricMapSlot* old = m->slots;
    int64_t oldCap = m->cap;
    m->slots = (LyricMapSlot*)lyric_alloc((uint64_t)newCap * sizeof(LyricMapSlot));
    memset(m->slots, 0, (size_t)newCap * sizeof(LyricMapSlot));
    m->cap = newCap;
    m->used = m->len;
    for (int64_t i = 0; i < oldCap; i++) {
        if (old[i].state == 1) {
            uint64_t h = map_hash(m, old[i].key);
            int64_t j = (int64_t)(h & (uint64_t)(newCap - 1));
            while (m->slots[j].state == 1) j = (j + 1) & (newCap - 1);
            m->slots[j].key = old[i].key;
            m->slots[j].val = old[i].val;
            m->slots[j].state = 1;
        }
    }
    free(old);
}

/* Smallest power-of-two capacity (at least MAP_MIN_CAP) holding `n` live
 * entries at load <= 1/2.  Growth fires at 3/4 and shrink at 1/8, so a
 * freshly fitted table is never immediately resized again. */
static int64_t map_fit_cap(int64_t n) {
    int64_t cap = MAP_MIN_CAP;
    while (n * 2 > cap) cap *= 2;
    return cap;
}

/* Returns the slot index for `key`: the occupied slot when present,
 * otherwise the first insertable (empty or tombstone) slot. */
static int64_t map_find(LyricMap* m, int64_t key) {
    uint64_t h = map_hash(m, key);
    int64_t i = (int64_t)(h & (uint64_t)(m->cap - 1));
    int64_t first_tomb = -1;
    for (;;) {
        LyricMapSlot* s = &m->slots[i];
        if (s->state == 0) return first_tomb >= 0 ? first_tomb : i;
        if (s->state == 2) {
            if (first_tomb < 0) first_tomb = i;
        } else if (map_key_eq(m, s->key, key)) {
            return i;
        }
        i = (i + 1) & (m->cap - 1);
    }
}

void lyric_map_set(LyricMap* map, int64_t key, int64_t val) {
    if (map->cap == 0 || (map->used + 1) * 4 >= map->cap * 3) {
        /* `used` counts occupied + tombstone slots, so a long-lived map under
         * steady set/remove churn of distinct keys accumulates tombstones and
         * would double capacity forever even while the LIVE size (`len`) stays
         * small.  Grow (cap*2) only when the live entries actually hit the load
         * threshold; otherwise rehash in place (same cap) to purge tombstones,
         * which resets `used` to `len`. */
        int64_t newCap;
        if (map->cap == 0) {
            newCap = MAP_MIN_CAP;
        } else if ((map->len + 1) * 4 >= map->cap * 3) {
            newCap = map->cap * 2;
        } else {
            /* A purge may also find the live set far below capacity (heavy
             * removal before the churn); rehash straight to a fitted size. */
            int64_t fit = map_fit_cap(map->len + 1);
            newCap = fit < map->cap ? fit : map->cap;
        }
        map_rehash(map, newCap);
    }
    int64_t i = map_find(map, key);
    LyricMapSlot* s = &map->slots[i];
    if (s->state == 1) {
        if (map->vals_are_refs) {
            elem_retain(map->vals_are_refs, val);
            elem_release(map->vals_are_refs, s->val);
        }
        s->val = val;
        return;
    }
    if (map->keys_are_strings) lyric_retain((void*)(intptr_t)key);
    elem_retain(map->vals_are_refs, val);
    if (s->state == 0) map->used++;
    s->key = key;
    s->val = val;
    s->state = 1;
    map->len++;
}

int32_t lyric_map_get(LyricMap* map, int64_t key, int64_t* out_val) {
    if (map->cap == 0) return 0;
    int64_t i = map_find(map, key);
    if (map->slots[i].state != 1) return 0;
    *out_val = map->slots[i].val;
    return 1;
}

int32_t lyric_map_contains(LyricMap* map, int64_t key) {
    int64_t v;
    return lyric_map_get(map, key, &v);
}

int32_t lyric_map_remove(LyricMap* map, int64_t key) {
    if (map->cap == 0) return 0;
    int64_t i = map_find(map, key);
    LyricMapSlot* s = &map->slots[i];
    if (s->state != 1) return 0;
    if (map->keys_are_strings) lyric_release((void*)(intptr_t)s->key);
    elem_release(map->vals_are_refs, s->val);
    s->state = 2;
    map->len--;
    /* Shrink once the live set drops below 1/8 of capacity, so capacity
     * tracks the live size rather than the high-water mark and the
     * snapshots below stay O(len).  Reaching 1/8 from the >= 1/4 load a
     * resize leaves takes at least cap/8 removals, so the O(cap) rehash is
     * amortised O(1) per removal. */
    if (map->cap > MAP_MIN_CAP && map->len * 8 < map->cap) {
        map_rehash(map, map_fit_cap(map->len));
    }
    return 1;
}

int64_t lyric_map_len(LyricMap* map) {
    return map->len;
}

/* Removes every entry: keys and ref-typed values are released and the table
 * returns to its never-populated state (cap 0), as after `lyric_map_new`. */
void lyric_map_clear(LyricMap* map) {
    for (int64_t i = 0; i < map->cap; i++) {
        if (map->slots[i].state == 1) {
            if (map->keys_are_strings) lyric_release((void*)(intptr_t)map->slots[i].key);
            elem_release(map->vals_are_refs, map->slots[i].val);
        }
    }
    free(map->slots);
    map->slots = 0;
    map->cap = 0;
    map->len = 0;
    map->used = 0;
}

/* Whether some entry holds `val` (a scalar slot, compared as the slot's bits). */
int32_t lyric_map_contains_value(LyricMap* map, int64_t val) {
    for (int64_t i = 0; i < map->cap; i++) {
        if (map->slots[i].state == 1 && map->slots[i].val == val) return 1;
    }
    return 0;
}

/* Whether some entry holds the String `val`, compared by text. */
int32_t lyric_map_contains_string_value(LyricMap* map, int64_t val) {
    for (int64_t i = 0; i < map->cap; i++) {
        if (map->slots[i].state == 1 &&
            lyric_string_eq((LyricString*)(intptr_t)map->slots[i].val, (LyricString*)(intptr_t)val)) return 1;
    }
    return 0;
}

/* Allocated slot capacity (power of two, or 0 when never populated).
 * Exposed for tests that assert the tombstone-churn resize path keeps
 * capacity bounded rather than ratcheting it up unboundedly. */
int64_t lyric_map_cap(LyricMap* map) {
    return map->cap;
}

/* Key/value snapshots for iteration (Std.Collections mapKeys/mapValues
 * and the dictGetKeys/dictGetValues surface).  Fresh rc=1 lists; the
 * list retains ref-typed entries itself (elems_are_refs from the map's
 * key/value flags), so the caller owns exactly one reference to the
 * list and none to the entries.
 *
 * O(len + cap), and cap is O(len): `lyric_map_remove` shrinks the table
 * once the live set falls below 1/8 of capacity, so a map that was
 * populated and then mostly cleared no longer keeps its peak capacity.
 * The output list is sized once up front. */
LyricList* lyric_map_keys(LyricMap* map) {
    LyricList* out = lyric_list_new(map->keys_are_strings);
    list_grow(out, map->len);
    for (int64_t i = 0; i < map->cap; i++) {
        if (map->slots[i].state == 1) lyric_list_push(out, map->slots[i].key);
    }
    return out;
}

int32_t lyric_map_equal(LyricMap* a, LyricMap* b, int32_t (*val_eq)(int64_t, int64_t)) {
    if (a == b) return 1;
    if (a->len != b->len) return 0;
    for (int64_t i = 0; i < a->cap; i++) {
        if (a->slots[i].state != 1) continue;
        int64_t other = 0;
        if (!lyric_map_get(b, a->slots[i].key, &other)) return 0;
        if (!val_eq(a->slots[i].val, other)) return 0;
    }
    return 1;
}

uint64_t lyric_map_hash(LyricMap* m, uint64_t (*key_hash)(int64_t), uint64_t (*val_hash)(int64_t)) {
    uint64_t acc = (uint64_t)m->len;
    for (int64_t i = 0; i < m->cap; i++) {
        if (m->slots[i].state != 1) continue;
        acc += lyric_hash_mix(key_hash(m->slots[i].key), val_hash(m->slots[i].val));
    }
    return acc;
}

LyricList* lyric_map_values(LyricMap* map) {
    LyricList* out = lyric_list_new(map->vals_are_refs);
    list_grow(out, map->len);
    for (int64_t i = 0; i < map->cap; i++) {
        if (map->slots[i].state == 1) lyric_list_push(out, map->slots[i].val);
    }
    return out;
}

uint64_t lyric_list_hash(LyricList* l, uint64_t (*elem_hash)(int64_t)) {
    int64_t n = lyric_list_len(l);
    uint64_t acc = (uint64_t)n;
    for (int64_t i = 0; i < n; i++) acc = lyric_hash_mix(acc, elem_hash(lyric_list_get(l, i)));
    return acc;
}
