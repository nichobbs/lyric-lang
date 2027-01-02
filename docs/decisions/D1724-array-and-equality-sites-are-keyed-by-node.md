# D1724: the array copy, zero and equality sites are keyed by node (#8613)

**Status:** accepted; implemented. Follows D1709 and D1722.

## Context

`arrayCopySites`, `arrayCopyExempt`, `arrayCopyGenericSites`, `arrayZeroSites`, `arrayZeroGenericSites`, `arrayCtorZeroArgs`, `recordEqSites` and `wrapEqSites` are read only by the checker and the typed-IR builder, which walk the same numbered file, and were keyed by source span.

## Decision

Each is keyed by the `NodeId` of its expression or `var` statement, and a node with id 0 is never recorded. The tables hold only what is read: `arrayZeroSites` is a set that also covers what `arrayZeroGenericSites` held, and `arrayCtorZeroArgs` lists the field names. An array field with no initializer is no longer recorded, since only the deleted AST lowering read that (D1722); T0156 for it is unchanged.
