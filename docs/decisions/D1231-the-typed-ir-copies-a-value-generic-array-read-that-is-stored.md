# D1231: the typed IR copies a value-generic array read that is stored (docs/70 phase 3c part 12)

**Status:** accepted; implemented. Fixes an instance of a generic function over `array[N, T]` that wrote into its caller's array (reported by 4b part 11).

## Decision

The checker records an array place read that is stored as a copy site (`arrayCopySites`, D167), but in a value-generic body it skips the record, because the length `N` is unresolved: the AST path records it again when it checks the specialisation that binds `N`. The typed IR builds the generic body itself, so `var r = a` and the returned `r` got no `XArrayCopy`, and a `Tir.Mono` instance shared its caller's storage. The checker now notes such a read in `SymbolTable.arrayCopyGenericSites` (a set of spans), `exemptArrayCopy` removes it again when no consumer stores the read, and `buildExpr` wraps an array-typed expression at either kind of site in `XArrayCopy`. The AST lowering does not read the new set.

## Verification

`tir_build_self_test.l`: `doubledOf` builds two `XArrayCopy` nodes and an index-only read builds none.
