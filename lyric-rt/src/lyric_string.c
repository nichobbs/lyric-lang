/* lyric_string.c — LyricString operations (D-N-006).
 *
 * A string is one contiguous allocation: the LyricString header followed
 * inline by the UTF-8 bytes.  All constructors return rc=1 objects whose
 * ownership transfers to the caller (ARC Rule 6).  Concatenation and the
 * formatting helpers never release their inputs (the caller keeps its
 * ownership; ARC Rule 5 — arguments are borrows).
 */
/* Panics here are raised with no lock held: they may recover in a guarded call. */
#define LYRIC_PANIC_RECOVERABLE
#include "lyric_rt.h"

#include <inttypes.h>
#include <math.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

void lyric_string_dtor(void* obj) {
    /* The data is inline; nothing to release.  lyric_release frees the
     * allocation itself after this returns. */
    (void)obj;
}

static LyricString* string_alloc(int64_t len) {
    if (len < 0 || (uint64_t)len > (SIZE_MAX / 2) - sizeof(LyricString) - 1) {
        lyric_panic_msg("string allocation size overflow", "lyric_string.c", __LINE__);
    }
    /* +1 so the data can always carry a trailing NUL, which makes
     * lyric_string_to_cstring cheap and debugger-friendly. */
    LyricString* s = (LyricString*)lyric_alloc(sizeof(LyricString) + (uint64_t)len + 1);
    atomic_store_explicit(&s->rc, 1, memory_order_relaxed);
    atomic_store_explicit(&s->weak, 1, memory_order_relaxed);
    s->dtor = lyric_string_dtor;
    s->len = len;
    s->cap = len + 1;
    LYRIC_STRING_DATA(s)[len] = 0;
    return s;
}

LyricString* lyric_string_from_literal(const uint8_t* data, int64_t len) {
    LyricString* s = string_alloc(len);
    if (len > 0) memcpy(LYRIC_STRING_DATA(s), data, (size_t)len);
    return s;
}

LyricString* lyric_string_concat(LyricString* a, LyricString* b) {
    int64_t alen = a ? a->len : 0;
    int64_t blen = b ? b->len : 0;
    if (alen < 0 || blen < 0 || alen > INT64_MAX - blen) {
        lyric_panic_msg("string concatenation length overflow", "lyric_string.c", __LINE__);
    }
    LyricString* s = string_alloc(alen + blen);
    if (alen > 0) memcpy(LYRIC_STRING_DATA(s), LYRIC_STRING_DATA(a), (size_t)alen);
    if (blen > 0) memcpy(LYRIC_STRING_DATA(s) + alen, LYRIC_STRING_DATA(b), (size_t)blen);
    return s;
}

int64_t lyric_string_len(LyricString* s) {
    return s ? s->len : 0;
}

uint8_t lyric_string_byte_at(LyricString* s, int64_t idx) {
    if (!s || idx < 0 || idx >= s->len) {
        lyric_panic_msg("string byte index out of bounds", "lyric_string.c", __LINE__);
    }
    return LYRIC_STRING_DATA(s)[idx];
}

int32_t lyric_string_eq(LyricString* a, LyricString* b) {
    if (a == b) return 1;
    if (!a || !b) return 0;
    if (a->len != b->len) return 0;
    if (a->len == 0) return 1;
    return memcmp(LYRIC_STRING_DATA(a), LYRIC_STRING_DATA(b), (size_t)a->len) == 0;
}

int32_t lyric_string_cmp(LyricString* a, LyricString* b) {
    int64_t alen = a ? a->len : 0;
    int64_t blen = b ? b->len : 0;
    int64_t n = alen < blen ? alen : blen;
    if (n > 0) {
        int c = memcmp(LYRIC_STRING_DATA(a), LYRIC_STRING_DATA(b), (size_t)n);
        if (c != 0) return c < 0 ? -1 : 1;
    }
    if (alen == blen) return 0;
    return alen < blen ? -1 : 1;
}

LyricString* lyric_string_from_int(int64_t v) {
    char buf[24];
    int n = snprintf(buf, sizeof buf, "%" PRId64, v);
    if (n < 0) n = 0;
    if (n >= (int)sizeof buf) n = (int)sizeof buf - 1;
    return lyric_string_from_literal((const uint8_t*)buf, (int64_t)n);
}

/* A `ULong` (and, zero-extended, a `UInt`) renders as its unsigned value:
 * the 64-bit pattern is the same as the signed `Long` one (docs/67 unsigned
 * integers share the signed lowering), so the sign is the caller's to name. */
LyricString* lyric_string_from_uint(uint64_t v) {
    char buf[24];
    int n = snprintf(buf, sizeof buf, "%" PRIu64, v);
    if (n < 0) n = 0;
    if (n >= (int)sizeof buf) n = (int)sizeof buf - 1;
    return lyric_string_from_literal((const uint8_t*)buf, (int64_t)n);
}

/* Whether the decimal m * 10^e10 parses back to v at the target width. */
static int round_trips(unsigned long long m, int e10, double v, int is_single) {
    char buf[40];
    snprintf(buf, sizeof buf, "%llue%d", m, e10);
    double back = is_single ? (double)strtof(buf, NULL) : strtod(buf, NULL);
    return back == v;
}

/* Whether any digit after the first `from` significant digits of v's exact
 * decimal expansion is non-zero. */
static int exact_tail_nonzero(double v, int from) {
    char exact[800];
    snprintf(exact, sizeof exact, "%.766e", v);
    int seen = 0;
    for (const char* c = exact; *c && *c != 'e'; c++) {
        if (*c < '0' || *c > '9') continue;
        if (seen++ >= from && *c != '0') return 1;
    }
    return 0;
}

/* .NET's default floating-point rendering, shared by Double and Float so the
 * native target prints the same text as --target dotnet: the shortest
 * decimal that parses back to the value (the nearer of two at that length,
 * the even one on an exact tie), in fixed notation when its decimal exponent
 * e (d.ddd x 10^e) satisfies -5 < e < max_digits and in scientific notation
 * ("1.5E+20", "1E-05": a sign and at least two exponent digits) otherwise.
 * max_digits is 17 for binary64 and 9 for binary32, matching
 * Double.ToString() / Single.ToString().  Checked against .NET 10 on 200,000
 * random bit patterns of each width and on every power of two; the only
 * differences are a few Double powers of two (2^-25 among them) for which
 * .NET's own output does not parse back to the value. */
static LyricString* format_shortest(double v, int is_single) {
    if (isnan(v)) return lyric_string_from_literal((const uint8_t*)"NaN", 3);
    if (isinf(v)) {
        if (v > 0) return lyric_string_from_literal((const uint8_t*)"Infinity", 8);
        return lyric_string_from_literal((const uint8_t*)"-Infinity", 9);
    }
    char out[64];
    int o = 0;
    if (signbit(v)) {
        out[o++] = '-';
        v = -v;
    }
    if (v == 0.0) {
        out[o++] = '0';
        return lyric_string_from_literal((const uint8_t*)out, (int64_t)o);
    }
    int max_digits = is_single ? 9 : 17;
    char digits[24];
    int nd = 0;
    int e = 0;
    /* The decimal digits of v, rounded below to each candidate length with
     * an exact tie going to the even digit.  printf's own rounding cannot be
     * used for that: glibc rounds a tie to even, the Windows CRT away from
     * zero.  Forty significant digits decide every case but a tail that
     * reads exactly "5000...": the tail f printed to the remaining digits is
     * within half a unit of the true tail, so a printed tail above or below
     * one half is one, and only an exact printed half needs the full
     * expansion (a binary64 has at most 767 significant digits) to tell a
     * true tie from a value just past it. */
    char sci[48];
    snprintf(sci, sizeof sci, "%.39e", v);
    char all[40];
    int na = 0;
    const char* x = sci;
    while (*x && *x != 'e') {
        if (*x >= '0' && *x <= '9' && na < (int)sizeof all) all[na++] = *x;
        x++;
    }
    int e_exact = atoi(x + 1);
    for (int p = 1; p <= max_digits; p++) {
        /* r: the nearest p-digit decimal, as m * 10^e10. */
        unsigned long long m = 0;
        for (int i = 0; i < p; i++) m = m * 10 + (unsigned long long)(all[i] - '0');
        int up = 0;
        if (all[p] > '5') {
            up = 1;
        } else if (all[p] == '5') {
            int beyond = 0;
            for (int i = p + 1; i < na && !beyond; i++) beyond = all[i] != '0';
            if (!beyond) beyond = exact_tail_nonzero(v, p + 1);
            up = beyond || (m & 1ULL);
        }
        if (up) m++;
        int e10 = e_exact - (p - 1);
        if (!round_trips(m, e10, v, is_single)) {
            /* Next to a power of two the rounding interval is lopsided, so r
             * can fall outside it while its neighbour on the far side of v
             * (one unit in the p-th digit) is inside.  No other p-digit
             * decimal can be: the interval is convex and contains v.  r's
             * parsed value lies on r's side of v, since parsing rounds
             * monotonically. */
            char rb[40];
            snprintf(rb, sizeof rb, "%llue%d", m, e10);
            double rback = is_single ? (double)strtof(rb, NULL) : strtod(rb, NULL);
            unsigned long long n = rback < v ? m + 1 : m - 1;
            if (n == 0 || !round_trips(n, e10, v, is_single)) {
                if (p < max_digits) continue;
            } else {
                m = n;
            }
        }
        char mb[24];
        int mlen = snprintf(mb, sizeof mb, "%llu", m);
        /* A carry (9.99 + 1 unit) or borrow (1.00 - 1 unit) changes the
         * digit count; the decimal exponent moves with it. */
        e = e10 + mlen - 1;
        nd = mlen;
        memcpy(digits, mb, (size_t)mlen);
        break;
    }
    while (nd > 1 && digits[nd - 1] == '0') nd--;
    if (e > -5 && e < max_digits) {
        if (e >= 0) {
            for (int i = 0; i <= e; i++) out[o++] = i < nd ? digits[i] : '0';
            if (nd > e + 1) {
                out[o++] = '.';
                for (int i = e + 1; i < nd; i++) out[o++] = digits[i];
            }
        } else {
            out[o++] = '0';
            out[o++] = '.';
            for (int i = 0; i < -e - 1; i++) out[o++] = '0';
            for (int i = 0; i < nd; i++) out[o++] = digits[i];
        }
    } else {
        out[o++] = digits[0];
        if (nd > 1) {
            out[o++] = '.';
            for (int i = 1; i < nd; i++) out[o++] = digits[i];
        }
        out[o++] = 'E';
        out[o++] = e < 0 ? '-' : '+';
        int ae = e < 0 ? -e : e;
        char eb[8];
        int en = snprintf(eb, sizeof eb, "%02d", ae);
        for (int i = 0; i < en; i++) out[o++] = eb[i];
    }
    return lyric_string_from_literal((const uint8_t*)out, (int64_t)o);
}

LyricString* lyric_string_from_float(double v) {
    return format_shortest(v, 0);
}

LyricString* lyric_string_from_float32(float v) {
    return format_shortest((double)v, 1);
}

LyricString* lyric_string_from_bool(int32_t v) {
    return v ? lyric_string_from_literal((const uint8_t*)"true", 4)
             : lyric_string_from_literal((const uint8_t*)"false", 5);
}

LyricString* lyric_string_from_char(int32_t codepoint) {
    /* Encode one Unicode scalar value as UTF-8. */
    uint8_t buf[4];
    int64_t n;
    uint32_t c = (uint32_t)codepoint;
    if (c < 0x80) {
        buf[0] = (uint8_t)c;
        n = 1;
    } else if (c < 0x800) {
        buf[0] = (uint8_t)(0xC0 | (c >> 6));
        buf[1] = (uint8_t)(0x80 | (c & 0x3F));
        n = 2;
    } else if (c < 0x10000) {
        buf[0] = (uint8_t)(0xE0 | (c >> 12));
        buf[1] = (uint8_t)(0x80 | ((c >> 6) & 0x3F));
        buf[2] = (uint8_t)(0x80 | (c & 0x3F));
        n = 3;
    } else {
        buf[0] = (uint8_t)(0xF0 | (c >> 18));
        buf[1] = (uint8_t)(0x80 | ((c >> 12) & 0x3F));
        buf[2] = (uint8_t)(0x80 | ((c >> 6) & 0x3F));
        buf[3] = (uint8_t)(0x80 | (c & 0x3F));
        n = 4;
    }
    return lyric_string_from_literal(buf, n);
}

LyricString* lyric_double_format_fixed(double x, int32_t decimals) {
    if (isnan(x)) return lyric_string_from_literal((const uint8_t*)"NaN", 3);
    if (isinf(x)) {
        return x > 0 ? lyric_string_from_literal((const uint8_t*)"Infinity", 8)
                     : lyric_string_from_literal((const uint8_t*)"-Infinity", 9);
    }
    if (decimals < 0 || decimals > 100) {
        lyric_panic_msg("formatFixed decimals out of range", "lyric_string.c", __LINE__);
    }
    /* A finite double has at most 309 integer digits. */
    char buf[448];
    int n = snprintf(buf, sizeof(buf), "%.*f", (int)decimals, x);
    if (n < 0 || (size_t)n >= sizeof(buf)) {
        lyric_panic_msg("formatFixed failed", "lyric_string.c", __LINE__);
    }
    /* printf writes the locale's separator; the invariant one is ".". */
    int out = 0;
    int separated = 0;
    for (int i = 0; i < n; i++) {
        char c = buf[i];
        if ((c >= '0' && c <= '9') || c == '-') {
            buf[out++] = c;
        } else if (!separated) {
            buf[out++] = '.';
            separated = 1;
        }
    }
    return lyric_string_from_literal((const uint8_t*)buf, out);
}

LyricString* lyric_string_substring(LyricString* s, int64_t start, int64_t len) {
    int64_t slen = s ? s->len : 0;
    if (start < 0 || len < 0 || start > slen || len > slen - start) {
        lyric_panic_msg("substring out of bounds", "lyric_string.c", __LINE__);
    }
    return lyric_string_from_literal(LYRIC_STRING_DATA(s) + start, len);
}

/* Encodes one Unicode scalar value as UTF-8 into `out` (>= 4 bytes) and
 * returns the byte count (1-4).  Shared by lyric_string_from_char and the
 * `.toLower()` re-encode path below. */
static int utf8_encode(uint32_t cp, uint8_t out[4]) {
    if (cp < 0x80) {
        out[0] = (uint8_t)cp;
        return 1;
    } else if (cp < 0x800) {
        out[0] = (uint8_t)(0xC0 | (cp >> 6));
        out[1] = (uint8_t)(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp < 0x10000) {
        out[0] = (uint8_t)(0xE0 | (cp >> 12));
        out[1] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
        out[2] = (uint8_t)(0x80 | (cp & 0x3F));
        return 3;
    }
    out[0] = (uint8_t)(0xF0 | (cp >> 18));
    out[1] = (uint8_t)(0x80 | ((cp >> 12) & 0x3F));
    out[2] = (uint8_t)(0x80 | ((cp >> 6) & 0x3F));
    out[3] = (uint8_t)(0x80 | (cp & 0x3F));
    return 4;
}

/* Decodes the UTF-8 sequence at data[i] (0 <= i < len).  On a well-formed
 * sequence sets *cp and *valid = 1, returning its length (1-4).  On a
 * malformed lead byte or a truncated trailing sequence, sets *cp to the raw
 * byte value, *valid = 0, and returns 1 — callers must advance by exactly
 * one byte and must not re-encode an invalid decode (it was never a real
 * code point). */
static int utf8_decode_at(const uint8_t* data, int64_t len, int64_t i, uint32_t* cp, int* valid) {
    uint8_t b0 = data[i];
    *valid = 1;
    if (b0 < 0x80) {
        *cp = b0;
        return 1;
    }
    if ((b0 & 0xE0) == 0xC0 && i + 1 < len && (data[i + 1] & 0xC0) == 0x80) {
        *cp = ((uint32_t)(b0 & 0x1F) << 6) | (uint32_t)(data[i + 1] & 0x3F);
        return 2;
    }
    if ((b0 & 0xF0) == 0xE0 && i + 2 < len && (data[i + 1] & 0xC0) == 0x80 && (data[i + 2] & 0xC0) == 0x80) {
        *cp = ((uint32_t)(b0 & 0x0F) << 12) | ((uint32_t)(data[i + 1] & 0x3F) << 6) | (uint32_t)(data[i + 2] & 0x3F);
        return 3;
    }
    if ((b0 & 0xF8) == 0xF0 && i + 3 < len && (data[i + 1] & 0xC0) == 0x80 && (data[i + 2] & 0xC0) == 0x80 &&
        (data[i + 3] & 0xC0) == 0x80) {
        *cp = ((uint32_t)(b0 & 0x07) << 18) | ((uint32_t)(data[i + 1] & 0x3F) << 12) |
              ((uint32_t)(data[i + 2] & 0x3F) << 6) | (uint32_t)(data[i + 3] & 0x3F);
        return 4;
    }
    *cp = b0;
    *valid = 0;
    return 1;
}

/* `s[i]` bracket indexing (#6237, D-progress-1006).  `i` is a BYTE offset —
 * consistent with this runtime's byte-indexed `.length`/`.substring` model
 * (D-N-006) — and the result is the Unicode scalar value encoded by the
 * well-formed UTF-8 sequence that starts at that offset, not the raw byte
 * (`native/plan/03-type-mapping.md`: converting between Char and a string
 * position requires UTF-8 iteration).  A `Char` is a BMP scalar value on
 * every target (docs/01 §2.1), so this panics — as an out-of-range offset
 * does — when the offset does not start a well-formed sequence (a
 * continuation byte or malformed/truncated input), when the sequence encodes
 * a supplementary-plane scalar (which needs no Char, but a String or code
 * point: `Std.String.codePointAt`), or when it encodes a surrogate code
 * point (only reachable through ill-formed CESU-style input).  The failure
 * text mirrors the managed targets' `stringIndexSurrogateMessage`, adjusted
 * for byte offsets. */
int32_t lyric_string_char_at(LyricString* s, int64_t idx) {
    int64_t len = s ? s->len : 0;
    if (!s || idx < 0 || idx >= len) {
        lyric_panic_msg("string index out of bounds", "lyric_string.c", __LINE__);
    }
    uint32_t cp;
    int valid;
    utf8_decode_at(LYRIC_STRING_DATA(s), len, idx, &cp, &valid);
    if (!valid || cp > 0xFFFF || (cp >= 0xD800 && cp <= 0xDFFF)) {
        lyric_panic_msg("string index: the byte offset does not start a BMP character, which is all a Char "
                        "can hold; use s.codeUnitAt(i) or Std.String.codePointAt(s, i)",
                        "lyric_string.c", __LINE__);
    }
    return (int32_t)cp;
}

/* The exact Unicode White_Space code-point set used by
 * `lyric-stdlib/std/char.l::isWhiteSpace` — kept byte-for-byte in sync by
 * hand (this runtime does not depend on the self-hosted stdlib) so
 * `.trim()` agrees with `Std.Char.isWhiteSpace` on every target. */
static int cp_is_lyric_whitespace(uint32_t cp) {
    if (cp >= 0x09 && cp <= 0x0D) return 1;   /* HT, LF, VT, FF, CR */
    if (cp == 0x20) return 1;                 /* SPACE */
    if (cp == 0x85) return 1;                 /* NEL */
    if (cp == 0xA0) return 1;                 /* NO-BREAK SPACE */
    if (cp == 0x1680) return 1;               /* OGHAM SPACE MARK */
    if (cp >= 0x2000 && cp <= 0x200A) return 1;  /* EN QUAD … HAIR SPACE */
    if (cp == 0x2028) return 1;               /* LINE SEPARATOR */
    if (cp == 0x2029) return 1;               /* PARAGRAPH SEPARATOR */
    if (cp == 0x202F) return 1;               /* NARROW NO-BREAK SPACE */
    if (cp == 0x205F) return 1;               /* MEDIUM MATHEMATICAL SPACE */
    if (cp == 0x3000) return 1;               /* IDEOGRAPHIC SPACE */
    return 0;
}

/* Shared by `.trim()`/`.trimStart()`/`.trimEnd()` (#6240): finds the byte
 * range `[*start, *end)` with leading/trailing Unicode `White_Space` code
 * points stripped. `*start == *end == len` when the whole string is
 * whitespace (or empty). `end` tracks the byte offset just past the last
 * non-whitespace code point seen so far during the SAME forward pass that
 * finds `start` — a single forward scan avoids needing to decode UTF-8
 * backwards from the end of the string. */
static void trim_bounds(const uint8_t* data, int64_t len, int64_t* out_start, int64_t* out_end) {
    int64_t start = len;
    int64_t end = len;
    int64_t i = 0;
    while (i < len) {
        uint32_t cp;
        int valid;
        int n = utf8_decode_at(data, len, i, &cp, &valid);
        if (!(valid && cp_is_lyric_whitespace(cp))) {
            if (start == len) start = i;
            i += n;
            end = i;
        } else {
            i += n;
        }
    }
    *out_start = start;
    *out_end = start == len ? len : end;
}

LyricString* lyric_string_trim(LyricString* s) {
    int64_t len = s ? s->len : 0;
    const uint8_t* data = len > 0 ? LYRIC_STRING_DATA(s) : NULL;
    int64_t start, end;
    trim_bounds(data, len, &start, &end);
    if (start == len) {
        return lyric_string_from_literal((const uint8_t*)"", 0);
    }
    return lyric_string_from_literal(data + start, end - start);
}

LyricString* lyric_string_trim_start(LyricString* s) {
    int64_t len = s ? s->len : 0;
    const uint8_t* data = len > 0 ? LYRIC_STRING_DATA(s) : NULL;
    int64_t start, end;
    trim_bounds(data, len, &start, &end);
    if (start == len) {
        return lyric_string_from_literal((const uint8_t*)"", 0);
    }
    return lyric_string_from_literal(data + start, len - start);
}

LyricString* lyric_string_trim_end(LyricString* s) {
    int64_t len = s ? s->len : 0;
    const uint8_t* data = len > 0 ? LYRIC_STRING_DATA(s) : NULL;
    int64_t start, end;
    trim_bounds(data, len, &start, &end);
    if (start == len) {
        return lyric_string_from_literal((const uint8_t*)"", 0);
    }
    return lyric_string_from_literal(data, end);
}

/* Full-Unicode-Character-Database *simple* case folding (#6779, widening
 * D-progress-831's five-script hand-written table): `kLowerTable`/
 * `kUpperTable` are generated from UnicodeData.txt's own "simple
 * lowercase/uppercase mapping" columns by
 * scripts/gen_unicode_case_tables.py — see
 * lyric_unicode_case_tables.inc's own header. Deliberately still not the
 * full `SpecialCasing.txt` rule set: no locale-conditional Turkish/Azeri
 * dotless-I folding of plain ASCII "I", no German ß -> "SS" expansion, no
 * final-sigma positional form — every mapping here is unconditional and
 * every output is a single scalar value (this runtime has no locale
 * concept and no 1-codepoint-to-N-codepoints case-conversion path). */
#include "lyric_unicode_case_tables.inc"

static uint32_t case_table_lookup(const CaseFoldEntry* table, size_t count, uint32_t cp) {
    size_t lo = 0;
    size_t hi = count;
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (table[mid].cp < cp) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    if (lo < count && table[lo].cp == cp) return table[lo].mapped;
    return cp;
}

static uint32_t cp_to_lower(uint32_t cp) {
    return case_table_lookup(kLowerTable, kLowerTable_count, cp);
}

static uint32_t cp_to_upper(uint32_t cp) {
    return case_table_lookup(kUpperTable, kUpperTable_count, cp);
}

/* ── Unicode general categories (issue #6858) ──────────────────────────
 *
 * `Std.Char`'s classification on the native target: the general category of
 * a code point from the generated range table
 * (lyric_unicode_category_tables.inc, Unicode 17.0.0), with the predicates
 * defined as .NET's `System.Char` and the JVM's `java.lang.Character` define
 * them by category.  A negative or out-of-range value, a surrogate half
 * (Cs) and any unassigned code point are not letters, digits, punctuation or
 * controls.  Case conversion is the simple one-to-one mapping the string
 * `.toLower()`/`.toUpper()` use above, so the two agree. */
#include "lyric_unicode_category_tables.inc"

enum {
    CAT_LU = 0, CAT_LL = 1, CAT_LT = 2, CAT_LM = 3, CAT_LO = 4,
    CAT_ND = 8,
    CAT_PC = 11, CAT_PD = 12, CAT_PS = 13, CAT_PE = 14, CAT_PI = 15, CAT_PF = 16, CAT_PO = 17,
    CAT_CC = 25,
    CAT_NONE = 255
};

static int cp_category(int32_t cp) {
    if (cp < 0) return CAT_NONE;
    uint32_t c = (uint32_t)cp;
    size_t lo = 0;
    size_t hi = sizeof kCategoryTable / sizeof kCategoryTable[0];
    while (lo < hi) {
        size_t mid = lo + (hi - lo) / 2;
        if (kCategoryTable[mid].last < c) {
            lo = mid + 1;
        } else if (kCategoryTable[mid].first > c) {
            hi = mid;
        } else {
            return kCategoryTable[mid].category;
        }
    }
    return CAT_NONE;
}

int32_t lyric_char_is_letter(int32_t cp) {
    int cat = cp_category(cp);
    return cat >= CAT_LU && cat <= CAT_LO;
}

int32_t lyric_char_category(int32_t cp) {
    int cat = cp_category(cp);
    return cat == CAT_NONE ? 29 : cat;
}

int32_t lyric_char_is_digit(int32_t cp) {
    return cp_category(cp) == CAT_ND;
}

int32_t lyric_char_is_upper(int32_t cp) {
    return cp_category(cp) == CAT_LU;
}

int32_t lyric_char_is_lower(int32_t cp) {
    return cp_category(cp) == CAT_LL;
}

int32_t lyric_char_is_punctuation(int32_t cp) {
    int cat = cp_category(cp);
    return cat >= CAT_PC && cat <= CAT_PO;
}

int32_t lyric_char_is_control(int32_t cp) {
    return cp_category(cp) == CAT_CC;
}

int32_t lyric_char_to_upper(int32_t cp) {
    return cp < 0 ? cp : (int32_t)cp_to_upper((uint32_t)cp);
}

int32_t lyric_char_to_lower(int32_t cp) {
    return cp < 0 ? cp : (int32_t)cp_to_lower((uint32_t)cp);
}

typedef uint32_t (*CaseMapFn)(uint32_t);

/* Shared by `.toLower()`/`.toUpper()`.  Unlike the old five-script table
 * (which only ever shrank, and only for U+0130), the full UCD table maps
 * some code points to a DIFFERENT UTF-8 byte length in either direction,
 * so a single "allocate at the input's length" pass is no longer safe.
 * Two passes instead: the first computes the exact output byte length
 * (decoding each input code point and re-measuring its mapped UTF-8
 * length without writing anything), the second allocates exactly that
 * size and writes it — no upper-bound guess, no panic-on-overflow guard
 * needed. */
static LyricString* string_case_map(LyricString* s, CaseMapFn mapFn) {
    int64_t len = s ? s->len : 0;
    if (len == 0) return string_alloc(0);
    const uint8_t* src = LYRIC_STRING_DATA(s);

    int64_t outLen = 0;
    int64_t i = 0;
    while (i < len) {
        uint32_t cp;
        int valid;
        int n = utf8_decode_at(src, len, i, &cp, &valid);
        uint32_t mapped = valid ? mapFn(cp) : cp;
        if (mapped == cp) {
            outLen += n;
        } else {
            uint8_t tmp[4];
            outLen += utf8_encode(mapped, tmp);
        }
        i += n;
    }

    LyricString* out = string_alloc(outLen);
    uint8_t* dst = LYRIC_STRING_DATA(out);
    int64_t o = 0;
    i = 0;
    while (i < len) {
        uint32_t cp;
        int valid;
        int n = utf8_decode_at(src, len, i, &cp, &valid);
        uint32_t mapped = valid ? mapFn(cp) : cp;
        if (mapped == cp) {
            memcpy(dst + o, src + i, (size_t)n);
            o += n;
        } else {
            uint8_t buf[4];
            int m = utf8_encode(mapped, buf);
            memcpy(dst + o, buf, (size_t)m);
            o += m;
        }
        i += n;
    }
    return out;
}

LyricString* lyric_string_to_lower(LyricString* s) {
    return string_case_map(s, cp_to_lower);
}

LyricString* lyric_string_to_upper(LyricString* s) {
    return string_case_map(s, cp_to_upper);
}

/* Ordinal (byte-exact) substring search — matches this runtime's existing
 * byte-indexed `.length`/`.substring` model (D-N-006).  An empty needle
 * matches at offset 0, mirroring the dotnet/JVM twins' `IndexOf("")` /
 * `indexOf("")`. */
static int64_t find_substring(const uint8_t* hay, int64_t hlen, const uint8_t* needle, int64_t nlen) {
    if (nlen == 0) return 0;
    if (nlen > hlen) return -1;
    int64_t last = hlen - nlen;
    int64_t i = 0;
    while (i <= last) {
        /* memchr skips to the next candidate first byte in bulk, so a scan
         * only pays memcmp at positions that can actually match. */
        const uint8_t* hit = (const uint8_t*)memchr(hay + i, needle[0], (size_t)(last - i + 1));
        if (!hit) return -1;
        i = (int64_t)(hit - hay);
        if (memcmp(hit, needle, (size_t)nlen) == 0) return i;
        i++;
    }
    return -1;
}

int64_t lyric_string_index_of(LyricString* haystack, LyricString* needle) {
    int64_t hlen = haystack ? haystack->len : 0;
    int64_t nlen = needle ? needle->len : 0;
    const uint8_t* hay = hlen > 0 ? LYRIC_STRING_DATA(haystack) : NULL;
    const uint8_t* nee = nlen > 0 ? LYRIC_STRING_DATA(needle) : NULL;
    return find_substring(hay, hlen, nee, nlen);
}

int64_t lyric_string_index_of_from(LyricString* haystack, LyricString* needle, int64_t from) {
    int64_t hlen = haystack ? haystack->len : 0;
    int64_t nlen = needle ? needle->len : 0;
    if (from < 0 || from > hlen) {
        lyric_panic_msg("indexOfFrom requires 0 <= from <= length", "lyric_string.c", __LINE__);
    }
    if (nlen == 0) return from;
    if (hlen - from < nlen) return -1;
    const uint8_t* hay = LYRIC_STRING_DATA(haystack) + from;
    int64_t r = find_substring(hay, hlen - from, LYRIC_STRING_DATA(needle), nlen);
    return r < 0 ? -1 : r + from;
}

static int ascii_fold(int c) {
    return (c >= 'A' && c <= 'Z') ? c + 32 : c;
}

int32_t lyric_string_ascii_case_compare(LyricString* a, LyricString* b) {
    int64_t alen = a ? a->len : 0;
    int64_t blen = b ? b->len : 0;
    const uint8_t* ad = alen > 0 ? LYRIC_STRING_DATA(a) : NULL;
    const uint8_t* bd = blen > 0 ? LYRIC_STRING_DATA(b) : NULL;
    int same = alen == blen;
    for (int64_t i = 0; i < alen; i++) {
        if (ad[i] >= 0x80) return -1;
        if (same) {
            if (bd[i] >= 0x80) return -1;
            if (ascii_fold(ad[i]) != ascii_fold(bd[i])) same = 0;
        }
    }
    for (int64_t i = 0; i < blen; i++) {
        if (bd[i] >= 0x80) return -1;
    }
    return same ? 1 : 0;
}

LyricString* lyric_string_concat_list(LyricList* parts) {
    int64_t n = parts ? parts->len : 0;
    int64_t total = 0;
    for (int64_t i = 0; i < n; i++) {
        LyricString* p = (LyricString*)(intptr_t)parts->data[i];
        total += p ? p->len : 0;
    }
    LyricString* s = string_alloc(total);
    uint8_t* out = LYRIC_STRING_DATA(s);
    for (int64_t i = 0; i < n; i++) {
        LyricString* p = (LyricString*)(intptr_t)parts->data[i];
        int64_t plen = p ? p->len : 0;
        if (plen > 0) {
            memcpy(out, LYRIC_STRING_DATA(p), (size_t)plen);
            out += plen;
        }
    }
    return s;
}

int32_t lyric_string_contains(LyricString* haystack, LyricString* needle) {
    return lyric_string_index_of(haystack, needle) >= 0 ? 1 : 0;
}

/* Backward variant of `find_substring`: the LAST matching byte offset, or
 * -1.  An empty needle matches at `haystack.length` (not offset 0),
 * mirroring the dotnet/JVM twins' `String.LastIndexOf("")` /
 * `String.lastIndexOf("")`. */
static int64_t find_substring_last(const uint8_t* hay, int64_t hlen, const uint8_t* needle, int64_t nlen) {
    if (nlen == 0) return hlen;
    if (nlen > hlen) return -1;
    for (int64_t i = hlen - nlen; i >= 0; i--) {
        if (memcmp(hay + i, needle, (size_t)nlen) == 0) return i;
    }
    return -1;
}

int64_t lyric_string_last_index_of(LyricString* haystack, LyricString* needle) {
    int64_t hlen = haystack ? haystack->len : 0;
    int64_t nlen = needle ? needle->len : 0;
    const uint8_t* hay = hlen > 0 ? LYRIC_STRING_DATA(haystack) : NULL;
    const uint8_t* nee = nlen > 0 ? LYRIC_STRING_DATA(needle) : NULL;
    return find_substring_last(hay, hlen, nee, nlen);
}

int32_t lyric_string_starts_with(LyricString* s, LyricString* prefix) {
    int64_t slen = s ? s->len : 0;
    int64_t plen = prefix ? prefix->len : 0;
    if (plen == 0) return 1;
    if (plen > slen) return 0;
    return memcmp(LYRIC_STRING_DATA(s), LYRIC_STRING_DATA(prefix), (size_t)plen) == 0 ? 1 : 0;
}

int32_t lyric_string_ends_with(LyricString* s, LyricString* suffix) {
    int64_t slen = s ? s->len : 0;
    int64_t xlen = suffix ? suffix->len : 0;
    if (xlen == 0) return 1;
    if (xlen > slen) return 0;
    return memcmp(LYRIC_STRING_DATA(s) + (slen - xlen), LYRIC_STRING_DATA(suffix), (size_t)xlen) == 0 ? 1 : 0;
}

/* Replace all non-overlapping occurrences of `oldValue` with `newValue`,
 * scanning left to right (#6240) — ordinal byte comparison, consistent
 * with every other search method in this file.  An empty `oldValue` is a
 * no-op: the dotnet twin (`String.Replace`) throws `ArgumentException` on
 * an empty old value, and the JVM twin (`String.replace`) instead
 * interleaves `newValue` between every character — two host-specific
 * quirks with nothing in common, and this runtime has no exception
 * mechanism to surface the dotnet behavior, so a safe no-op is the
 * deliberate native-specific choice rather than copying either quirk.
 * Two passes: the first counts occurrences so the output is allocated at
 * its exact final size (no realloc churn), the second builds it. */
LyricString* lyric_string_replace(LyricString* s, LyricString* oldValue, LyricString* newValue) {
    int64_t slen = s ? s->len : 0;
    int64_t oldLen = oldValue ? oldValue->len : 0;
    int64_t newLen = newValue ? newValue->len : 0;
    const uint8_t* data = slen > 0 ? LYRIC_STRING_DATA(s) : NULL;
    const uint8_t* oldData = oldLen > 0 ? LYRIC_STRING_DATA(oldValue) : NULL;
    const uint8_t* newData = newLen > 0 ? LYRIC_STRING_DATA(newValue) : NULL;

    if (oldLen == 0) {
        return lyric_string_from_literal(data, slen);
    }

    int64_t count = 0;
    int64_t i = 0;
    while (i <= slen - oldLen) {
        if (memcmp(data + i, oldData, (size_t)oldLen) == 0) {
            count++;
            i += oldLen;
        } else {
            i++;
        }
    }
    if (count == 0) {
        return lyric_string_from_literal(data, slen);
    }

    if (newLen > oldLen && count > (INT64_MAX - slen) / (newLen - oldLen)) {
        lyric_panic_msg("string replace length overflow", "lyric_string.c", __LINE__);
    }
    LyricString* out = string_alloc(slen + count * (newLen - oldLen));
    uint8_t* dst = LYRIC_STRING_DATA(out);
    int64_t o = 0;
    i = 0;
    while (i < slen) {
        if (i <= slen - oldLen && memcmp(data + i, oldData, (size_t)oldLen) == 0) {
            if (newLen > 0) memcpy(dst + o, newData, (size_t)newLen);
            o += newLen;
            i += oldLen;
        } else {
            dst[o] = data[i];
            o += 1;
            i += 1;
        }
    }
    return out;
}

const char* lyric_string_to_cstring(LyricString* s) {
    int64_t len = s ? s->len : 0;
    char* buf = (char*)malloc((size_t)len + 1);
    if (!buf) lyric_panic_msg("OOM in lyric_string_to_cstring", "lyric_string.c", __LINE__);
    if (len > 0) memcpy(buf, LYRIC_STRING_DATA(s), (size_t)len);
    buf[len] = '\0';
    return buf;
}

void lyric_cstring_free(const char* p) {
    free((void*)p);
}

LyricList* lyric_string_utf8_bytes(LyricString* s) {
    if (!s || s->len == 0) return lyric_list_new(0);
    return lyric_list_from_bytes(LYRIC_STRING_DATA(s), s->len);
}
