# D1027 - The JVM TIR lowering boxes `stringToUtf8Bytes` as a byte slice (docs/70 phase 4b, slice 36)

**Status:** accepted and implemented; the general conversion of a slice at a host call that takes or returns a `byte[]` (D991 item 3) is still open.

## Context

`stringToUtf8Bytes` returns a `slice[Byte]`, an `Object[]` of `java.lang.Byte` (D991, D1024). The host call that produces the bytes returns a primitive `byte[]`, so a function that called it fell back with "a host call result of a byte, char or array type".

## Decision

1. **`stringToUtf8Bytes(s)` lowers as the host's `String.getBytes(UTF_8)` followed by a boxing loop** (`emitBoxBytes`): a new `Object[]` of the array's length, each element `LBoxByte` of the signed byte at that index, so the result is the slice representation and a read of it masks to the unsigned value (D1024).
2. **The general host-array conversion stays open.** A host member that takes or returns a `byte[]`, `char[]` or other array still falls back; that is the `CvToSlice` work of D991 item 3.

## Tests

`scripts/ci/jvm-via-tir/utf8.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: the bytes of `"h\u{e9}"` (a two-byte code point above 127), their count and their unsigned sum.
