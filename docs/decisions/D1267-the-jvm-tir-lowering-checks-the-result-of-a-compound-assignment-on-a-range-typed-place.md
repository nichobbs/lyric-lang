# D1267 - The JVM TIR lowering checks the result of a compound assignment on a place of an inline range type

**Status:** shipped

Extends D1255 and D1265 (the families of the functions strict mode refuses; unsigned ranges).

`x += n` on a place of an inline range type (`Int range 0 ..= 3`) fell back with "a compound assignment on Int range 0 ..= 3": `primOf` knew the scalar kinds, not `TRefined`, and `lowerCompoundOp` compared the operand's type with the place's.

- `lowerCompoundOp` works on the integers the place is held as (`primOf` of the place type without its range) and compares the operand types without their ranges.
- The result of a compound assignment on a place of a range type is checked against the range before it is stored (`checkRangeOfStore`, through the unsigned-aware `emitRangeGuard` of D1265). This is the TIR lowering's own check, as `Lyric.LlvmTir.assignSlot` does for native: the elaborated `var` assignment of the AST path does not reach the TIR.
- The panic reads `RangeViolated: <subject> must be in <type>`. The subject is the one the checker recorded for the assignment's span, else `value`, and the checker records none for a local `var`'s compound assignment, so the TIR path says `value` where the AST path names the variable (`Rg.bump x`). The end-to-end check compares the two messages up to the subject. Naming the variable needs the local's name in the typed IR's `LocalId`, which only a `LocalDecl` carries; reported with the census.

**Operators on a range-typed operand stay on the AST path.** A first version of this slice also let `primOf` see through a range, so `a + b` on range operands lowered from TIR; CI's `range_refinement_self_test` (`every assignment to a refined var is checked`) showed the cost. The type checker gives `c + 1` the range type of `c`, so the typed IR builder inserts no range check where the sum is assigned to a range-typed `var` (`c = c + 1`: a conversion exists only from the underlying type to the range), and the AST path's check of every assignment was what enforced the range. Lowering the operator from TIR stored 4 into a `0 ..= 3` variable. An arithmetic result needs the underlying type in the typed IR (a builder change, reported with the census to the owner of the builder); until then `rangebinary.l` pins the fallback.

`scripts/ci/jvm-via-tir/rangeops.l` (2 of 2 from TIR; 1 of 2 before), `rangeopspanic.l` (2 of 2; the panic), `rangebinary.l` (the pinned fallback) and `unsignedhigh.l` (the TIR-only check of D1265's bounds above 2^31, which the AST path gets wrong, #9786).
