# D940: unsigned arithmetic, module-level `val`s and unreachable tails on the JVM TIR path (docs/70 phase 4b, slice 9)

Status: accepted; shipped. Slice 9 of the plan of D930.

## Decision

1. **`UInt` and `ULong`** are the `int` and `long` of `Int` and `Long` (as `typeExprToJvm` has them), with the AST lowering's operations: literals as their two's-complement bits, `+`, `-`, `*`, the bitwise operators and `==`/`!=` as the signed instructions, `/` and `%` as `divideUnsigned` and `remainderUnsigned`, the orderings as `compareUnsigned` against zero, and `toString` as `toUnsignedString`. Negation and the conversions between the signed and unsigned kinds stay on the AST path.

2. **Module-level `val`s of the unit's package** are `getstatic <package class>.<name>` at the JVM type the code generator registered (`TirLookups.global`, from `moduleVals`); a global of another package, a `const` or a `val` the code generator has no static for stays on the AST path. An assignment to a global is `putstatic`.

3. **Unreachable tails.** After an `if` whose branches all return, the join label has no predecessor; a frame there, or a label at the end of the method, is rejected by the verifier. The lowering drops a trailing label nothing jumps to (`trimDeadTail`) before it appends the implicit return, and appends none after a return, a throw or a jump.

## Verification

`scripts/ci/jvm-via-tir/numeric.l` is built both ways by `jvm-via-tir-e2e.sh` (unsigned comparison, division, remainder, `ULong` addition across the sign bit, `toString` of a value above `Int.MAX`, module `val`s of `Int` and `String`).
