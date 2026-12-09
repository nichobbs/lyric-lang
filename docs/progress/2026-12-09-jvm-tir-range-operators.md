# JVM on TIR: operators and compound assignments on inline range types (docs/70 phase 4b part 14, D1267)

An operand of an inline integer range type is the `int` or `long` it is held as, so operators and comparisons on one lower from TIR, and the result of a compound assignment on a place of a range type is range-checked before it is stored (D1267). The panic names the subject the checker recorded, else `value`: for a local `var`'s compound assignment the TIR path says `value` where the AST path names the variable.

Fixtures: `rangeops.l` (4 of 4 from TIR), `rangeopspanic.l` (2 of 2; both paths panic `RangeViolated`, compared up to the subject) and `unsignedhigh.l` (the TIR-only check of `UInt` ranges with bounds above 2^31, D1265).

Census: the partial census of the `compiler-self-tests-jvm` steps showed five fallbacks of this family (three `an operator on Int range ...`, two compound assignments). The e2e corpus has no fallback of it left; its remaining one is `unitgeneric`'s `Id.apply`.
