# D1464 - MSIL checks a compound assignment to a range-typed array, list or map element from the typed IR (docs/70 phase 4c part 28)

**Status:** accepted; implemented. Extends D1411 (a compound assignment to a refined local or field). Closes #10049.

## Context

D1411 lowered `age += 1` and `d.level *= 2` on a refined local or a field of a non-generic record: the operation runs, its result is checked against the range (`guardRefinedResult`) and the checked value is stored. The element forms (`a[i] += v` on an `array[N, Int range ...]`, `xs[i] += v` on a `List`, `m[k] += v` on a `Map`) still refused with "an assignment to a refined place", so a function with one stayed on the AST path and was refused in strict mode.

## Decision

`lowerElemCompound` and `lowerMapElemCompound` take the type of the place and check the result of the operation against the range before it is stored (`guardRefinedResult`), with the subject `element`, the text the AST path's assert gives (`RangeViolated: element must be in Int range 0 ..= 10`). A range type of a kind `guardRefinedResult` does not cover stays on the AST path, as for a local.

## Verification

`scripts/ci/msil-via-tir/refined_elem_compound.l` (2 of 14 functions from TIR, the others being the AST-only `__lyric_range_N` helpers; output identical to the AST build, the last compound assignment leaves the range and exits 134 with the same first line of the message).

## Remaining

Shapes of the refined-place family that still refuse in strict mode, counted in the census with their reasons: an `out` or `inout` parameter of a range type ("a refined parameter": it is checked on entry and again as the function leaves), a compound assignment to a field of a generic record whose argument is a range type, and a `for` over a range whose bound is a range-typed value (the builder produces an ill-formed range node, I0003). None occurs in the standard library, the ecosystem libraries, the examples or their tests (strict census of part 27, #8613).
