# D1323: an `inout` array element with a `Long` index and `==` on slices lower from TIR on the JVM (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends D1022-era array places and #8218.

## Problem

Two single constructs kept their functions on the AST path: an array element passed `out` or `inout` whose index is a `Long` (`an array index of type Long`, `inout_array_element_self_test`), and `==` / `!=` on two slices (`an operator on slice[Int]`, `fixed_array_self_test`, #8218).

## Decision

The place lowering of an indexed `out`/`inout` argument accepts every index type a read accepts (`isArrayIndexTy`: `Int`, `Long`, `Byte`, `UInt`, `ULong`); `lowerArrayIndex` narrows it with the bounds check. `==` and `!=` of two slices compare the references, as the AST lowering does.

## Verification

`scripts/ci/jvm-via-tir/longindexslice.l`: 5 of 5 functions from TIR, output identical to the AST path. `inout_array_element_self_test` and `fixed_array_self_test` lose those two fallbacks.
