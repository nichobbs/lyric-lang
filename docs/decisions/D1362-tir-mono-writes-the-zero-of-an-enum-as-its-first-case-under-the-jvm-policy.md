# D1362: `Tir.Mono` writes the zero value of an enum as its first case under the JVM policy (docs/70 phase 4b part 19, #9919)

**Status:** accepted; implemented. Extends D1338 and D1359 (zero values of arrays written as ordinary nodes under the JVM policy).

## Decision

`zeroExpr` answers an enum, a type with no type parameters whose every case has no payload, with the construction of its first case, under the policy that expands zero arrays (`MCtx.expandArrayZeros`, the JVM's). `var modes: array[2, Mode]` is then a list literal of two `Idle` constructions, a record with an enum field has a zero, and `array[3, Bucket]` of a `ref record` is written out element by element as before. The `XZeroValue` the JVM lowering cannot make ("a zero value of array[2, Mode]") no longer reaches it for these. A union with a payload case, and a generic one, have no zero here, as before. MSIL and native keep their own zero values; `T.default()` at an enum is unchanged on them.

## Verification

`scripts/ci/jvm-via-tir/arrayzeros.l` (in `jvm-via-tir-e2e.sh`): an array of an enum, of a record with an enum field and of `ref record`s, every function from TIR (0 of 1 before), output identical to the AST build. `fixed_array_self_test.l` lowers 61 of 61 functions on the JVM (two "a zero value of array[" fallbacks before).
