# D1709: the typed-IR builder's site tables move to node keys where the reader sees the checked file (#8613)

**Status:** accepted; implemented for the first group. Follows D1708.

## Context

The tables the typed-IR builder reads were keyed by source span. A `NodeId` key is safe only where the reader walks the same numbered file the checker recorded. The builder does, since it already reads `exprTypes` by node. Some tables in the same group have other readers: the mode check reads `asyncCallSites` from a rewritten file, and the open-binding tables share one key space (`unsolvedCallSites`, `localBindingTypeSites`, `hoistOperandTypeSites`, `openPropagateOperands` and others).

## Decision

`recordArithSites`, `recordCopySites`, `invariantCtorSites` and `byRefDotCallSites` are keyed by `NodeId`. A node with id 0 is never recorded. The checker records `r += s` under the statement, so the builder marks the sum it synthesises for it as a record operator.

`asyncCallSites` moves with the tables the pipeline reads, and the open-binding tables move together in one later step.
