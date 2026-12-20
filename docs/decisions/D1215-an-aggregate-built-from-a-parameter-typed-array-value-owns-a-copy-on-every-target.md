# D1215: an aggregate built in a generic body from a parameter-typed value at an array owns a copy, pinned on every target (docs/70 phase 3c part 11, #9760)

**Status:** accepted; verified, no compiler change. Extends D1152 and D1157.

## Context

#9760 said that a tuple, `Option[T]` or other aggregate built from a `T` that is an array at the instance still shared storage with its source. D1152 copies at the stored value (constructor field, `let`, assignment, `return`) and D1157 at the elements of tuple and list literals, which together cover every construction shape of the issue; the issue had no reproduction beyond its text.

## Decision

The case is written as a permanent fixture: `wrap[T]` (`Option`), `pairOf[T]` (tuple), `hold[T]` (record field) and `listOf[T]` (list) instantiated at `array[2, Int]`, the caller mutating its source array after the call and reading the aggregate. On the JVM (AST and TIR, 9 of 9 from TIR), native (TIR only, 9 of 9) and MSIL (the fixed arrays still on the AST path) every case reads the original values. No `Tir.Mono` change is needed; #9760 is closed by the fixture.

## Verification

`scripts/ci/native-via-tir/arrayagg.l` through `native-via-tir-e2e.sh`, `jvm-via-tir/arrayagg.l` through `jvm-via-tir-e2e.sh`, `msil-via-tir/arrayagg.l` through `msil-via-tir-e2e.sh`.
