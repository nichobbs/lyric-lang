# D1235: the typed IR zero-fills a value-generic array declared without an initializer (docs/70 phase 3c part 12)

**Status:** accepted; implemented. Reported by 4b part 12 (`filledWith` of `fixed_array_self_test.l`, a `NullPointerException` in the JVM instance).

## Decision

An array local with no initializer starts as its zero value. The checker records that (`arrayZeroSites`, D167) only when the length is known, and a value-generic body is checked once with an unresolved length, so `var r: array[N, Int]` had no recorded zero and the typed IR built `TsVar(decl, None)`; an instance made from it held a null array. The checker now notes such a declaration in a value-generic body in `SymbolTable.arrayZeroGenericSites` (a set of spans, read only by the typed-IR builder), and `buildLocalCore` gives it `XZeroValue(array[N, T])`, which `Tir.Mono` substitutes with the rest of the type. Whether the element type has a zero stays the specialisation's check (T0156, as before): the AST path still checks each specialisation. The AST lowering does not read the new set.

## Verification

`tir_build_self_test.l`: `filledWith` builds one `XZeroValue`. `tir-builder-shapes-e2e.sh` `value_generic_array_zero` builds and runs `filledWith[3](10)` (exit code 0).
