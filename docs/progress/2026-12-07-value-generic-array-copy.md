# 2026-12-07: a value-generic array read that is stored is copied in the typed IR (D1231)

An instance of a generic function over `array[N, T]` built from the typed IR wrote into the caller's array: the checker leaves the copy sites of a value-generic body to the specialisation, which the typed IR does not use. `SymbolTable.arrayCopyGenericSites` records them at the generic span and the builder wraps them in `XArrayCopy`. Cases in `tir_build_self_test.l`.
