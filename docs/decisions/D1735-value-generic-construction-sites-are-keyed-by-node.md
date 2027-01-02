# D1735: the value-generic construction sites are keyed by node (#8613)

**Status:** accepted; implemented. Follows D1708, D1724 and D1729.

## Context

`valueRecordCtorSites` and `valueUnionCtorSites` name the lengths of each construction of a value-generic record or union (D169, #8149). The middle end spells them on the construction before monomorphisation. Both were keyed by source span. The marking ran after `withArrayLens`, whose type rewrite rebuilds nodes without ids.

## Decision

Both tables are keyed by the construction's `NodeId`, and node 0 records nothing. The marking runs first, on the checked file, before `normalizeDeclarations`, `renameByRefReceivers` and `withArrayLens`. The rewrites between the check and the marking keep the ids of constructions.

`valueTypeArgSites` and `arrayTypeLens` stay keyed by span: they name type expressions, and `TypeExpr` has no `NodeId`. `distinctSynthSpans` stays for the span-keyed tables of synthesised code.
