# JVM on TIR: the zero value of nested arrays of records, record array fields and distinct types over arrays (docs/70 phase 4b part 18, D1359)

`Tir.Mono` writes the zero of an `array[N, array[M, Cell]]`, of a record with an array field (`ref record Bucket { hits: array[2, Int] }`) and of a distinct type over an array (`type Row = array[2, Int]`) as ordinary nodes under the JVM policy, so the functions holding them lower from TIR. The limits are `maxExpandedArrayLen` (256 per dimension) and `maxExpandedArrayNodes` (4096 in all, each row of a nested array taking `budget / n`); over them, or for an enum element, the zero value stays on the AST path and `a zero value of array[` stays in `strictTolerated`.

Pinned by `scripts/ci/jvm-via-tir/zeronested.l` (5 of 5 from TIR; `array[256, Cell]` at the limit) and `zerobound.l` (`array[257, Cell]` stays a fallback). Census of `fixed_array_self_test.l` on the JVM: 2 fallbacks before, 1 after (an array of enums).
