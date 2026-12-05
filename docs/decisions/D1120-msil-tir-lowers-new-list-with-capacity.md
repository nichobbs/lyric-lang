# D1120: `newListWithCapacity` is lowered from TIR on dotnet (docs/70 phase 4c, part 6, slice 7)

**Status:** accepted; implemented.

## Decision

`newListWithCapacity(n)` of the standard library's collections kernel is `newList` with a capacity hint: the argument is evaluated for its effects and dropped, and the list is a fresh `List<T>` (`MListOp(LoCtor)`), as the AST lowering builds it. A result that is not a `List` of a lowered element type falls back as before.

## Verification

`scripts/ci/msil-via-tir/builtins2.l` builds a list with it and sums the elements.
