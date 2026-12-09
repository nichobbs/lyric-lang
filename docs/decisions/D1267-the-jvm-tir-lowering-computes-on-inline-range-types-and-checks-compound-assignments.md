# D1267 - The JVM TIR lowering computes on inline range types and checks the result of a compound assignment

**Status:** shipped

Extends D1255 and D1265 (the families of the functions strict mode refuses; unsigned ranges).

An operand of an inline range type (`Int range 0 ..= 9`) fell back with "an operator on Int range 0 ..= 9", and `x += n` on a place of a range type with "a compound assignment on Int range 0 ..= 3": `primOf` knew the scalar kinds, not `TRefined`, and `lowerCompoundOp` compared the operand's type with the place's. The census listed five such functions in the self-tests that use range subtypes.

- `primOf` sees through an inline range over `Int`, `Long`, `UInt` or `ULong` to its integer representation (a floating range keeps the fallback), so an operator or comparison works on the `int` or `long` the operand is held as, and the operand types of a compound assignment are compared without their ranges.
- The result of a compound assignment on a place of a range type is checked against the range before it is stored (`checkRangeOfStore`, through the unsigned-aware `emitRangeGuard` of D1265). This is the TIR lowering's own check, as `Lyric.LlvmTir.assignSlot` does for native: the elaborated `var` assignment of the AST path does not reach the TIR.
- The panic reads `RangeViolated: <subject> must be in <type>`. The subject is the one the checker recorded for the assignment's span, else `value`, and the checker records none for a local `var`'s compound assignment, so the TIR path says `value` where the AST path names the variable (`Rg.bump x`). The end-to-end check compares the two messages up to the subject. Naming the variable needs the local's name in the typed IR's `LocalId`, which only a `LocalDecl` carries; reported with the census.

`scripts/ci/jvm-via-tir/rangeops.l` (4 of 4 from TIR; 2 of 4 before), `rangeopspanic.l` (2 of 2; the panic) and `unsignedhigh.l` (the TIR-only check of D1265's bounds above 2^31, which the AST path gets wrong, #9786).
