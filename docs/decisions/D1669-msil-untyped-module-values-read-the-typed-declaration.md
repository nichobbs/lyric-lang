# D1669: MSIL types untyped module values from the typed declaration (#8894)

**Status:** accepted; implemented. Follows D1642.

## Context

A module `val` with no annotation got its field type from a second, AST-walking inference (`inferUntypedStaticValMsilType`), which had to predict what the lowering of the initialiser would produce. D1642 had already typed annotated values from `TPackage.vals`, which holds a type for every value.

## Decision

Both sites read `headerValMsil` for every module value. The inference and the helpers only it used are deleted.
