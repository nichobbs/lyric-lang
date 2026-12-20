# 2026-12-14: JVM TIR compares records, unions and options by value (D1220)

docs/70 phase 4b, part 11, slice 7 (census groups "an operator on Std.Core::Option[...]", "an operator on <record or union>").

- `Jvm.TirLower.lowerBinary` lowers `==`/`!=` on two operands of a record, union or option type through `lowerHostEquality` (`__lyricKeyEq`), as the AST lowering does.
- Fixture `scripts/ci/jvm-via-tir/valueeq.l`: 7 of 7 functions lowered from TIR. The census listed these operators on `Option[String]` (4), `Option[Bool]` (3), `Option[Int]` (5), `WidgetStatus` (3), `WireNode` (2) and `Pair2` (3) in the artifacts of main's run 47765549095; the after-count comes from this PR's CI.
- Left in "an operator on <T>": arithmetic and ordering on distinct and range types (D1192 keeps them on the AST path on purpose).
