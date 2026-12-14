# D1412 - MSIL lowers range and constant patterns on floats, `List.toList` and `List.remove` from the typed IR (docs/70 phase 4c part 22)

**Status:** shipped (first slice of #10047; the issue stays open)

A range pattern on a `Double` or `Float` (`case 0.0 ..= 1.0`, `case 1.0 .. 2.0`) lowers with the ordered comparisons of `emitFloatRangeBounds`, so a NaN matches no range, as on the AST path (`x >= lo and x <= hi`); an integer literal end on a floating subject is read as its value. A constant pattern (`case @half`) on a floating `val` compares with `bne.un`, so a NaN never matches. `List.toList()` on a `List` is the shallow copy `GetRange(0, Count)` and `List.remove(x)` is `List<T>.Remove`, answering whether an element was removed.

Still tolerated under #10047 (the issue stays open): `Int.toInt`, `slice.slice`, a list index that is not an `Int`, inlined module values of type `Byte`, a local of type `func(Unit): Unit`, a captured `Unit` local, and `for` loops over `slice[(X, Int)]`. `scripts/ci/msil-via-tir/float_patterns_lists.l` (in `msil-via-tir-e2e.sh`) shows the five covered shapes lower from the typed IR; `list_tolist`, `float32`, `nan_compare`, `const_pattern` and `list_tuple_elem_methods` self-tests pass under `LYRIC_MSIL_TIR_STRICT=1`.
