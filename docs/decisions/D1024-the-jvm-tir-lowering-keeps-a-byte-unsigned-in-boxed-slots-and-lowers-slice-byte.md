# D1024 - The JVM TIR lowering keeps a `Byte` unsigned in boxed slots and lowers `slice[Byte]` (docs/70 phase 4b, slice 35)

**Status:** accepted (the coordinator approved the representation as the one the AST path emits) and implemented for boxed slots, `slice[Byte]` as `Object[]`, fields, statics, cells, literals, comparisons and call results; the host-array conversion (`byte[]` at a host call) is D991 item 3 and still a fallback.

## Context

docs/59 section 4.3 and D-progress-639 settled the canonical JVM form of a `Byte` value as the unsigned 0..255 in an int; every producer normalises (`maskByteUnsigned`) and a comparison masks both operands. A `Byte` in a boxed or erased slot is the `java.lang.Byte` that `LBoxByte` makes (it narrows with `i2b`, so it holds the signed value), and unboxing re-masks. The TIR lowering refused every `Byte` crossing a boxed slot (`rejectByteBox`), so every `slice[Byte]`, `List[Byte]`, `Option[Byte]` and generic payload of a `Byte` stayed on the AST path (about a quarter of the remaining fallbacks).

## Decision

1. **Boxing and unboxing follow the AST path.** A `Byte` entering a boxed or erased slot is `LBoxByte`; leaving one is `checkcast Byte`, `byteValue` and `& 255` (`emitUnerase`). `rejectByteBox` is gone.
2. **`slice[Byte]` is an `Object[]` of `java.lang.Byte`**, like every slice (D991): a literal boxes each element, a read unboxes and masks, `for`, `length`, `append`, `concat` and `slice` are unchanged. The `byte[]` the AST path keeps in a local for a match-bound payload never crosses a boundary, so no function lowered from TIR sees one; a host call's `byte[]` is converted at the call (D991 item 3, not done here).
3. **Every read that can sign-extend is masked**: a `byte` field (`getfield`), a pattern binding of one, a cell's element, a static, and the result of a call (`ireturn` narrows a `byte` result to the signed value). A `Byte` literal is its value `& 255`.
4. **A `Byte` captured by reference (a `var` a lambda assigns) stays a fallback**: the lowering has no array form for its cell (`a cell of a type with no array form`), so the function stays on the AST path whose output is the specified one.
5. **A `Byte` comparison is an `int` comparison**, because every producer yields the canonical form; arithmetic on `Byte` (`+`, `*`, compound assignment, which wrap and re-mask) stays a fallback.

## Tests

`scripts/ci/jvm-via-tir/bytes.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: values of 128 and above through a slice (a loop, an index read, `append`, `concat`), an `Option` payload, a `List`, a record field and a call result, with equality and ordering above 127. The first build printed `-1` for a record field of 255, which led to item 3.
