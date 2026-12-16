# D1445 — The MSIL backend lowers a wire's `bootstrap` from the typed IR

**Status:** accepted, implemented

Third slice of the typed-IR wires (D1443, D1444, docs/70 §13).

## Decision

`Msil.TirLower.tirWireBootstrap` builds the `bootstrap` of a `TWireDecl` as one function in the backend (not part of the package's TIR): its
parameters are the `@provided` members in declaration order; its body first declares each other member as a variable (`TsVar` with no
initialiser), then assigns each in the order `wireBuildOrder` gives (D1444), and ends with one store per exposed binding. A read of a member
(`XGlobal` of its symbol) is a read of that local, and a lambda that reads one captures it **by reference** (`CmByRef`, the captured-local cell
of D1432): the lambda sees the value when it runs, after `bootstrap`, exactly as the JVM's lambda reads the wire's field (D1444). So a read
inside a lambda is not a build-order dependency on either target: a lambda in `a` that reads `b`, with `b` reading `a` eagerly, builds on both,
and only eager reads make a cycle (T0235, D1443). The stores to the static fields are the wire intrinsic `IoWire(<Wire key>, "$store$<binding>")`
on the binding's local, which `lowerWireStore` lowers to the value and `stsfld` of the static field the code generator pre-allocated
(`wireFieldTokens`, exposed to the lowering as `TirLowerEnv.wireField`). The intrinsic is internal to this function: no source program or package
interface writes it.

`lowerWireMsil` uses the lowered body as the function's body and locals when the lowering covers every member and the type of each exposed
binding is the field's type the AST registered (`wireFieldMsilTypes`); the exposed static fields, the accessors and the `IoWire` call ABI
(`<Wire>_bootstrap(provided...)`, `<Wire>_<binding>()`) are unchanged. Otherwise the wire stays on the AST path and is counted:
`TirCensus.wireFallbacks` is printed (`wire fallback: ...`) and is a strict failure (`strictFailures`); `wires lowered from TIR: N` counts the
others. A `scoped[S]` binding is a wire fallback naming #2972 (as on the JVM, D1444), which the AST path still turns into a panic naming the
same issue.

`scripts/ci/msil-via-tir-e2e.sh` asserts the `wire`, `wire2` (forward read, unannotated `val`, `bind`, `match`, two exposed bindings) and `wire3`
(a lambda in `service` reading `tag`, which is built after it) fixtures lower their wire from TIR and print the specified output.

A `@provided` member may be exposed (`Lyric.WireExpand` accepts it, and the AST path stores every exposed name): the `bootstrap` stores its
parameter to the static field like any binding. `Tir.Verify`'s `wire-expose` rule (D1443) said an exposed name had to be a binding, which
rejected that program as I0003; it now requires a member of the wire. The accessor of an exposed `@provided` member cannot be called from source
yet (the builder types the accessor of an exposed `singleton` or annotated `val` only), so the store is unobservable until it can.

## Not done here

The AST path of `lowerWireMsil` stays until the strict census is zero across the compiler self-test steps and the ecosystem suites; deleting it
belongs with the MSIL AST lowering removal.
