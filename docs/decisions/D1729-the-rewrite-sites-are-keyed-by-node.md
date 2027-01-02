# D1729: the conversion, covariant and show sites are keyed by node (#8613)

**Status:** accepted; implemented. Follows D1708 and D1724.

## Context

`argConversionSites`, `covariantSites` and `showSites` drive rewrites in the middle end, which run on the file the checker numbered. They were keyed by source span.

## Decision

Each is keyed by the `NodeId` of the converted, covariant or stringified node (a literal pattern's own id for a pattern), and a node with id 0 is never recorded. The rewrites look a node up by its id, and the call that wraps a stringified operand has no id, so no table types it as the operand.
