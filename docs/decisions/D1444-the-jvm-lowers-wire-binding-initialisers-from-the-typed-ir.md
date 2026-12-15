# D1444 — The JVM lowers wire binding initialisers from the typed IR

**Status:** accepted, implemented

Second slice of the typed-IR wires (D1443, docs/70 §13): `Jvm.Codegen.buildWire` no longer lowers a binding initialiser with the AST
expression lowering when the typed IR carries the wire.

## Decision

`TirLower.tirWireInits` lowers each binding of the unit's `TWireDecl` as a function with no parameters that returns the binding's type
(`wireMemberAsFn`), in the order `Lyric.Tir.Walk.wireBuildOrder` gives (Kahn's algorithm over the members' reads of each other, ties in
declaration order; a read inside a lambda body is not a dependency, since the lambda runs after `bootstrap`). `Jvm.Lowering.lowerWire` emits each
as the private static method `bootstrap$init$<member>()` of the wire class, as before, from the `LFunc` instead of from loose instructions
(`LWireBinding.lowered`). A read of a member inside an initialiser is `XGlobal` of its symbol (`Pkg::Wire::member`), lowered as `getstatic` of
the wire class's field (`wireMemberOf`).

The emitted class shape and the `IoWire` ABI (static `bootstrap(provided...)` and one accessor per exposed binding) are unchanged except for the
access of the wire class's static fields: package-private, not private. A lambda in an initialiser that reads another binding is a class of its
own, and reads the field with `getstatic` when it runs, after `bootstrap` (so a binding built after the one holding the lambda is seen, which is
why a read inside a lambda is not a build-order dependency). Lambda classes were named after the package (`<pkg>$TirLam$<n>`, JVM package of the
package class) and the wire class is `<pkg path>/<Wire>`, a different runtime package; the lambdas of a wire's initialisers are now named
`<wire class>$TirLam$<n>` (`TirLowerEnv.lambdaOwner`), the wire's own runtime package, so the field needs no wider access than package-private
and no code outside the wire's package can read or write it. (The AST lowering rejected such a lambda with J008, so no program relied on the old
shape.)

The wire is emitted from the typed IR only when every member lowers and every field type it gives is the type the AST gives (the accessor
signatures and call sites are registered from the AST types). Otherwise the whole wire stays on the AST path and is counted:
`TirCensus.wireFallbacks` is printed in the census (`wire fallback: ...`) and is a strict-mode violation (`tirStrictViolations`), so no wire keeps
the AST lowering unnoticed; `wires lowered from TIR: N` counts the others. A `scoped[S]` binding (carried as `TwScoped`) is not lowered by any
backend (#2972): a wire with one is a wire fallback naming #2972, and the AST path ignores the binding as before.

`scripts/ci/jvm-via-tir-e2e.sh` asserts that the `wires` and `wires2` fixtures lower their wire from TIR and compares their output with the AST
path's and with the specified output (`wires2`: a forward read, an unannotated `val`, a `bind`, a lambda reading a binding, a `match` in an
initialiser).

## Not done here

The AST path of `buildWire` stays until the strict census is zero across the compiler self-test steps and the ecosystem suites; deleting it
belongs with the JVM AST lowering removal (D1125).
