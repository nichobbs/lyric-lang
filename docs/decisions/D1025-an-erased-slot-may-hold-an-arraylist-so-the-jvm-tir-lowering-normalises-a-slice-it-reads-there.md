# D1025 - An erased slot may hold an `ArrayList`, so the JVM TIR lowering normalises a slice it reads there (docs/70 phase 4b, slice 36)

**Status:** accepted and implemented. Refines D991 (item 1: "`slice[T]` is `Object[]`") and records what D991's own entry does not say: its item 3 (the host-array conversion at a host call) is not implemented, and a slice at a host call stays a fallback.

## Context

D991 chose `Object[]` as the one representation of `slice[T]` on the TIR path because the AST path already uses it at every signature, field and global boundary. That holds for typed positions, not for an erased `Object` slot: the AST path keeps in a generic record's field (`Box[slice[Box[Int]]]`'s `v`) the `ArrayList` its bracket literal builds. A TIR-lowered reader that cast that slot to `Object[]` threw `ClassCastException` (found by 3c part 8's structural `toString` helper reading a value an AST-path caller built).

## Decision

1. **Where the lowering takes a slice out of an erased slot it normalises it, it does not cast**: `emitUneraseSlice` copies a `List` with `toArray()` and casts anything else to `Object[]`. It applies to every unerase of a slice (a `CvUnerase`, a loop element, a lambda parameter).
2. **The write side needs nothing**: a slice a TIR-lowered function builds is an `Object[]`, and the AST path reads an `Object[]` where it expects either.
3. **A host array at a host call is still not converted** (D991 item 3): `CvToSlice` and a slice passed to a host member that takes an array stay fallbacks. `stringToUtf8Bytes` is the one array producer lowered so far (D1024).

## Tests

`scripts/ci/jvm-via-tir/collfallbacks.l`: an AST-path producer (a `match` over a tuple, which stays on the AST path) builds `Held(v = [a, b, 5])` and `heldTotal`, lowered from TIR, reads the field as a slice; `slices.l` also reads a slice from a generic record built on the TIR path.
