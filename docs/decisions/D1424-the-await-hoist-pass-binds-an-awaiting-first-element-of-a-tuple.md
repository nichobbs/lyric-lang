# D1424 - the await-hoist pass binds an awaiting first element of a tuple (docs/70 phase 4c part 23)

**Status:** shipped (#10044: `ifArmOperand` and `matchArmOperand` of `await_hoist_typed_self_test.l`)

D1414 made the pass bind an awaiting first element of a list or slice literal, because the lowerings create the list before its elements, so the element is not on an empty stack. A tuple is the same: the MSIL `LyricTuple` is built, then each element is evaluated, boxed and added. An `if` or `match` operand whose arm awaits (`pairValue((if c { None } else { Some(await five()) }, 1))`) was the first element of a tuple and was left in place, so the await ran with the new tuple on the evaluation stack and the function fell back with "an await while operands are on the evaluation stack".

`isListLit` of `Lyric.Tir.AwaitHoist` now answers true for a tuple as well as a list literal. The pass is shared by the native and the JVM pipelines; for them the extra temporary is a local ahead of the statement and changes nothing a program can observe.

`scripts/ci/msil-via-tir/await_tuple_first.l` (registered in `msil-via-tir-e2e.sh`, 7 of 7 lowered from TIR) covers an `if` and a `match` as the first element.
