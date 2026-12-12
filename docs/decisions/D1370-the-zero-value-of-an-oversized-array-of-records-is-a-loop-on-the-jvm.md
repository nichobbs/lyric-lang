# D1370: the zero value of an oversized array of records is a loop on the JVM (docs/70 phase 4b part 19, #9919)

**Status:** accepted; implemented. Extends D1359 (zero values written as nodes under the JVM policy, at most 256 elements of one array and 4096 in all).

## Decision

Where `Tir.Mono` cannot write a zero array out (more than 256 elements, or more than the 4096-node budget shared by nested arrays), under the JVM policy it writes the builtin `arrayFill(N, zero)`: `N` a literal and `zero` the zero of ONE element (a record, distinct type or enum through `zeroExpr`, or a row written the same way). `Jvm.TirLower.lowerArrayFill` makes the `ArrayList` of `N` elements the JVM holds such an array as, evaluating `zero` once per element in a loop, so the elements are distinct values and the method stays small. A nested row that cannot be written out sends the whole array to the loop (a mix of written-out and looped rows overran the 64 KiB method limit). An array of primitives stays `XZeroValue`, a typed Java array. The "a zero value of array[" reason leaves `strictTolerated`.

## Verification

`scripts/ci/jvm-via-tir/zerobound.l` (`array[257, Cell]` and `array[17, array[256, Cell]]`): 3 of 3 functions from TIR (two fallbacks before), output `big=7 wide=3` identical to the AST build; `zeronested.l` 5 of 5 and `arrayzeros.l` 1 of 1 unchanged; `fixed_array_self_test.l` 61 of 61.
