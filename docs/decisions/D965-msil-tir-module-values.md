# D965: the MSIL TIR lowering reads module-level values (docs/70 phase 4c)

Status: accepted; shipped. Slice 8 of the plan of D961.

## Decision

`XGlobal(sym, [])` of a module-level `val` is resolved through the lookup of D963 (`externOf`) from the DefPath key `Pkg::name`: when the AST lowering inlined the value (an `Int`-range literal registered in `constValues` under `<package>/<name>`, with its type from `constValueTypes`) the lowering emits the constant (`ldc.i4` for `Int`, `Char` and `Bool`, `ldc.i8` for `Long`), otherwise it loads the static field the package's class declares (`staticValTokens` under `<package>.<name>`) and the registered MSIL type must equal the node's. A value in neither registry is a fallback. Assignment to a `var` global stays a fallback.

## Verification

`scripts/ci/msil-via-tir/globals.l` (an inlined `Int`, a `String`, a `Double` and a `Long`), run both ways by `msil-via-tir-e2e.sh`: every function lowers from TIR and the output equals the AST build's.
