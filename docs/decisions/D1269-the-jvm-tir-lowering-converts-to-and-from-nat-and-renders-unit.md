# D1269 - The JVM TIR lowering converts to and from `Nat` and renders a `Unit`

**Status:** shipped

Extends D1255 (the long tail of strict mode).

`n.toInt()` on a `Nat`, `i.toNat()` on an `Int` and `toString(u)` of a `Unit` fell back ("builtin Nat.toInt(Nat): Int", "builtin Int.toNat(Int): Nat", "toString of Unit"): `convBuiltin` knew no `Nat`, and the `toString` lowering no `Unit`.

- `.toNat()` on `Int`, `Long`, `Double`, `Float`, `Byte` and `Char` is the checked conversion of docs/01 section 2 (#7661): the value widened to `long` (a `Float` to `double`) goes through the package class's `__lyricToNat` or `__lyricToNatD` helper, which panics `toNat: value must be non-negative` on a negative value or a NaN; a `Byte` (masked to its unsigned value) and a `Char` are non-negative by construction. The helpers are the ones the AST lowering marks, so they are emitted for a package that calls the conversion from TIR alone.
- A `Nat` is a `long`: `Nat.toInt` truncates as `Long.toInt` does (`l2i`) and `Nat.toLong` is the value itself.
- `toString` of a `Unit` runs the expression for its effects and renders `()`, as the AST lowering does. A `Never` operand keeps the fallback.

`scripts/ci/jvm-via-tir/natconv.l` (6 of 6 from TIR; 2 of 6 before) is run against the AST path's output.
