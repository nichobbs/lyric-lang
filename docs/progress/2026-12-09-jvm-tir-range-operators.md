# JVM on TIR: compound assignments on inline range types (docs/70 phase 4b part 14, D1267)

`x += n` on a place of an inline integer range type lowers from TIR: the operator works on the integers the place is held as, and the result is range-checked before it is stored (D1267). The panic names the subject the checker recorded, else `value`: for a local `var`'s compound assignment the TIR path says `value` where the AST path names the variable.

An operator on a range-typed operand (`a + b`, `c + 1`) stays on the AST path. A first version lowered it too and CI's `range_refinement_self_test` caught the miscompile: the checker gives `c + 1` the range type of `c`, so the typed IR has no range check where it is assigned to a range-typed `var`, and the AST path's check of every assignment is what enforces the range. The fix belongs in the typed IR builder (an arithmetic result is the underlying type); see D1267.

Fixtures: `rangeops.l` (2 of 2 from TIR), `rangeopspanic.l` (2 of 2; both paths panic `RangeViolated`, compared up to the subject), `rangebinary.l` (the pinned fallback) and `unsignedhigh.l` (the TIR-only check of `UInt` ranges with bounds above 2^31, D1265).
