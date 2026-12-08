# 2026-12-08: a value-generic array without an initializer is zero-filled in the typed IR (D1235)

`var r: array[N, Int]` in a generic body gets `XZeroValue(array[N, Int])`, which an instance substitutes; before, the instance's local was null. `SymbolTable.arrayZeroGenericSites` carries the checker's note to the builder.
