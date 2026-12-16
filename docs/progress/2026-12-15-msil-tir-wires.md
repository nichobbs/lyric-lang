# 2026-12-15 - MSIL: a wire's bootstrap from the typed IR (docs/70, D1445)

`lowerWireMsil` takes the `bootstrap` of a wire from `Msil.TirLower.tirWireBootstrap` when the unit's `TWireDecl` (D1443) lowers: provided members
as parameters, bindings as locals in `wireBuildOrder` order, lambdas capturing the bindings they read, exposed bindings stored to their static
fields by the internal `$store$` wire intrinsic. A wire that stays on the AST path is a census line and a strict failure (`wire fallback`);
`wires lowered from TIR: N` counts the rest. `msil-via-tir-e2e.sh` asserts three fixtures (`wire`, `wire2`, `wire3`).
