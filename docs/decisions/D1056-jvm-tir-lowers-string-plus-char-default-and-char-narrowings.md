# D1056: the JVM TIR lowering covers `String + Char`, the checked narrowings to `Char` and `T.default`

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

- **`s + c`** with a `Char` right operand appends the character: `String.valueOf(char)` then the concatenation, as the AST lowering does. Every other non-`String` right operand of a `String` operator stays a fallback with its type in the reason.
- **`Int.toChar`, `Long.toChar` and `Double.toChar`** are the checked narrowings of D-progress-1006: the package helpers `__lyricToChar(long)` (an `Int` widens first) and `__lyricToCharD(double)`, which panic unless the value is a scalar value of the BMP, marked as used helpers.
- **`T.default`** of a specialised generic is the zero of the node's type (`0`, `false`, `0.0`, `null` for a reference). The AST lowering's erased form pushes `null` for every type, which a primitive caller then unboxes to a `NullPointerException`; the TIR lowering knows the type and gives the zero.
- `lowerShort` no longer has a catch-all arm: all four `ShortOp` cases are handled. The doc comments of `TirHostField` and `findHostField` now say the queried class is the owner of a field read, not the class that declares it (the JVM resolves a field on its superclasses).

The fixture `scripts/ci/jvm-via-tir/charops.l` runs through both paths in `jvm-via-tir-e2e.sh`.
