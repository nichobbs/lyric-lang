# D1220 - JVM TIR compares records, unions and options by value

**Status:** shipped

`a == b` and `a != b` on a record, a union or an option (`Option[String]`, `Option[Bool]`, `Ui.PluginWidgets::WidgetStatus`, `Ui.Diff::WireNode`) was a fallback of the JVM TIR lowering ("an operator on <T>"): `lowerBinary` handled numbers, `String`, enums and host values only. Lyric `==` is value equality on every reference type, and the AST lowering compares any two non-`String` reference operands through the package's null-safe `__lyricKeyEq` helper (D172's relation), which each record and union class backs with its generated `equals`. `Jvm.TirLower.lowerBinary` now does the same for two operands of the same named type that is a record, a union or an option: the existing `lowerHostEquality` (the helper, negated for `!=`). A distinct or range type is a wrapper class this does not compare, an enum keeps its identity comparison, and an ordering operator on such a type is still a fallback (only numbers and `String` are ordered).

Pinned by `scripts/ci/jvm-via-tir/valueeq.l` in `jvm-via-tir-e2e.sh` (7 of 7 functions lowered from TIR, output identical to the AST path: equal and unequal records, unions of different cases, equal and unequal options).
