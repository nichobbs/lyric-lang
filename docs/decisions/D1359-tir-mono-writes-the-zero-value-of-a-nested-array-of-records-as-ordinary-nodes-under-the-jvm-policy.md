# D1359: `Tir.Mono` writes the zero value of a nested array of records as ordinary nodes under the JVM policy (docs/70 phase 4b part 18)

**Status:** accepted; implemented. Extends D1338 and #9919.

## Problem

`var g: array[2, array[3, Cell]]` is `XZeroValue(array[2, array[3, Cell]])`. D1338 wrote out an array of records or distinct types only when the element type is itself a named type; an array of arrays of records reached the JVM lowering, which has no zero element for a record and refused it (`a zero value of array[3, Cell]`).

## Decision

Under the JVM policy (`MCtx.expandArrayZeros`) the element of the expanded array may be an array: each row is an `XListLit` of its own, typed as the row, built by the same function. The limits are named: `maxExpandedArrayLen` (256, each dimension) and `maxExpandedArrayNodes` (4096 elements in all, one budget shared by the whole zero value; a depth limit of 8 stops a record that holds an array of itself). An array over either limit, an element type with no `zeroExpr`, or another policy keeps the zero value as it is; `strictTolerated` keeps `a zero value of array[` for those.

Likewise the zero of a record whose field is an array (`ref record Bucket { hits: array[2, Int] }`) and of a distinct type over an array (`type Row = array[2, Int]`): `zeroExpr` writes the field's or wrapped array's zero as `XZeroValue` for a primitive element and as a list literal otherwise, under the same policy.

## Verification

`scripts/ci/jvm-via-tir/zeronested.l` (an array of arrays of records, `array[256, Cell]` at the limit, an array of records with an array field and an array of a distinct type over an array) and `zerobound.l` (`array[257, Cell]` stays a fallback, with the AST path's output).
