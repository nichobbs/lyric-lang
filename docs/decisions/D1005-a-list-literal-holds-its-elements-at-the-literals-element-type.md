# D1005 - A list literal holds its elements at the literal's element type

**Status:** accepted, implemented in `Lyric.Tir.Build` (docs/70 phase 3c; found by phase 4b's JVM sweep)

## Decision

`val xs: slice[Long] = [5000000000, 1]` built `1` as an `Int` node inside a `slice[Long]` literal (the same for `List[Long]`, and for an `Int` variable among `Long` elements), so a backend that lowers the literal with one element type met an element of another and fell back to the AST path. Only a range-typed `List` literal converted its elements (D-progress for #8031).

The builder now converts every element of a slice, array or `List` literal to the literal's element type with `convertValue` (`literalElems`, replacing `rangeCheckedElems`): an integer literal that fits is a literal of that type, an `Int` variable is a `CvWiden` node, a value of a range type is range-checked as before, and an element that cannot be converted is kept as built. The rule is the one an argument or a returned value already follows (D929).

## Tests

`tir_build_self_test.l`: a `slice[Long]` literal with an `Int` literal element and with an `Int` variable element holds only `Long` elements. The JVM sweep's `scripts/ci/jvm-via-tir/collfallbacks.l` (a `List` literal of another element type) now lowers from TIR, so `jvm-via-tir-e2e.sh` no longer expects the "a list literal element" fallback there.
