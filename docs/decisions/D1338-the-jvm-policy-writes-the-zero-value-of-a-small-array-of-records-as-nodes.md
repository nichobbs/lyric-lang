# D1338: `Tir.Mono` writes the zero value of a small array of records or distinct types as ordinary nodes under the JVM policy (docs/70 phase 4b part 17)

**Status:** accepted; implemented. Extends D1320's `Tir.Mono` policy flags and #9919.

## Problem

`var a: array[N, Cell]` with no initializer is `XZeroValue(array[N, Cell])`. The JVM holds such an array as a list and has no zero element for a record or a distinct type, so `lowerArrayZero` refused it (`a zero value of array[N, Cell]`) and the function stayed on the AST path. `Tir.Mono.zeroExpr` already writes the zero of a record (each field at its literal default or its own zero) and of a distinct type (the wrapped underlying zero) as ordinary nodes, for `T.default()` in a generic body.

## Decision

Under the JVM policy (`functionsOnly` without `ownParamInstances`; `MCtx.expandArrayZeros`), `XZeroValue(array[N, T])` where `T` is a named type whose `zeroExpr` exists and `0 < N <= 256` becomes a list literal of `N` such expressions, each element its own value. A larger `N`, an element type with no `zeroExpr`, or any other policy (MSIL's `ownParamInstances` entry, native) keeps the zero value as it is. `strictTolerated` keeps `a zero value of array[` for the cases left.

## Verification

`scripts/ci/jvm-via-tir/zerorecs.l` (an array of a record and of a distinct type, read and written, from TIR, output identical to the AST path).
