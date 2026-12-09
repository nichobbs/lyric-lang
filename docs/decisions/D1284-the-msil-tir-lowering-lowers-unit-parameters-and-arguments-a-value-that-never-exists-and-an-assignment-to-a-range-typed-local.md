# D1284: the MSIL TIR lowering lowers `Unit` parameters and arguments, a value that never exists, and an assignment to a range-typed local (docs/70 phase 3c part 14)

**Status:** accepted; implemented. Extends D271 (`Unit` is an ordinary value), D1193 and D1055 (the JVM's lowerings of the same), D1254 and D1281 (range checks from TIR).

## Context

Three MSIL lowering fallbacks of the compiler corpus were reported as builder gaps and are not: `Tir.Build` emits the right nodes, and the strings are the MSIL lowering's own: "a Unit parameter", "a Unit argument" and "a conversion: CvFromNever of Never to Int", and the "assignment to a refined place" hazard that kept every function with such an assignment on the AST path.

## Decision

1. **`Unit` parameter.** The AST lowering registers a `Unit` parameter as `void` in the signature and gives the header's slot the type `object` (the `null` of D271). The lowering accepts a `Unit` parameter whose registered type is either, passed by value and not the receiver, registers its slot as `object`, and never reads it (a read of a `Unit` local leaves nothing).
2. **`Unit` argument.** The argument is evaluated for its effects and `ldnull` is pushed for the `object` slot of the callee's parameter; any other parameter type keeps the fallback.
3. **`CvFromNever`.** The operand ends the path (it throws or returns); when it does not (a local of type `Never`) `ldnull; throw` does. No value is materialised, so a join takes its stack shape from the arms that reach it. A body whose end is dead code (the rest of an expression after such a value) ends in `ldnull; throw` instead of falling off the end of the method, which the CLR rejects as an invalid program.
4. **Assignment to a range-typed local.** `refinedHazard` no longer refuses a plain assignment of a value the builder checked into the range (`CvRangeCheck`, D1281); a compound assignment or an unchecked value keeps the fallback. The check's subject is `<package>.<function> <variable>` (`lowerExprChecked`), from the names of the function's `var`s (`LCtx.localNames`): the checker records subjects only for fields and elements.

## Verification

`scripts/ci/msil-via-tir/unitparam.l` (4 of 4), `nevermatch.l` (3 of 3) and `rangearith.l` (4 of 4, was an expected fallback), identical to the AST path in `msil-via-tir-e2e.sh`.
