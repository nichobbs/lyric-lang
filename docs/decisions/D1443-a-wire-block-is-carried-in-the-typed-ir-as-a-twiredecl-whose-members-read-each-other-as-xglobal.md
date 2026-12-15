# D1443 — A `wire` block is carried in the typed IR as a `TWireDecl` whose members read each other as `XGlobal`

**Status:** accepted, slice 1 (model, builder, verifier) implemented

Implements the model half of Q-TIR-006 A (D1186) for wires, docs/70 §6 and §13.

## Context

A `wire { ... }` block was the one declaration family whose code the typed IR did not carry. `Jvm.Codegen`'s `buildWire` lowered
each binding initialiser with the AST expression lowering, the MSIL backend did the same, and the native backend had no wires. Only
a call of a wire's factory or accessor was TIR (`IoWire`, D684). That blocked deleting the JVM AST lowering (D1125) and, after it,
the MSIL one.

Two shapes were considered:

1. A wire declaration in the TIR (`TWireDecl`), each backend lowering it to its existing class.
2. Desugaring each wire into ordinary TIR: static fields, a generated `bootstrap` function and accessor functions.

## Decision

Shape 1. `TPackage.wires: List[TWireDecl]` (default empty, so every pass that rebuilds a package and every reader that does not
know wires keeps compiling). A `TWireDecl` holds the wire's symbol (the DefPath `Pkg::Wire`), its members in **declaration order**
and the exposed names. A `TWireMember` holds a symbol (`Pkg::Wire::name`, interned with `memberDefPath`), a kind
(`TwProvided` | `TwSingleton` | `TwLocal` | `TwBind`), the declared (or, for an unannotated `val`, the checker-inferred) type and, for
every kind but `@provided`, the initialiser as a `TExpr` of that type. A `bind` is stored under the simple name of its interface, as
both backends already do. A `scoped[S]` binding is carried as `TwScoped(scopeName)` with its typed initialiser, so no member is outside the TIR; no backend lowers it yet (#2972) and each reports it by name rather than skipping it silently. A wire with parameters or a docs/58
template member is counted uncovered and not carried (`Lyric.WireExpand` has removed templates before the build).

A read of a member inside an initialiser is `XGlobal(sym = <member symbol>)`, not `XLocal`: the checker types a wire in one flat
scope with no `LocalId`s, and every function-body pass assumes a `LocalId` frame. The builder records each member as a `TSkVal`
symbol entry so the verifier resolves the read. A backend lowers a member read as `getstatic <wire class>.<name>`.

The order in which `bootstrap` builds the members (and the `W0001` cycle error) is the backends' existing topological sort,
computed from the `XGlobal` reads of the initialisers instead of from the AST; the TIR does not fix an order, so a forward
reference (`svc` reading `adapter` declared after it) stays legal.

Passes rewrite a member initialiser as the body of a function with no parameters (`wireMemberAsFn`, `mapWires`), exactly as
`moduleValAsFn` and `mapModuleVals` do for module values (D1035): `Tir.Loops`, `AwaitHoist`, `Propagate`, `Unsigned`, `Erase`,
`Mono` and `Contracts` map `wires` with the lambda they map `vals` with. `Tir.Verify` checks each initialiser as such a function
body (so it has the declared type), that a member name is unique, that a `@provided` member has no initialiser and every other
member has one, and that each exposed name is a binding of the wire (`wire-member-unique`, `wire-provided`, `wire-init`,
`wire-expose`).

## Cycles and member reads

A member reading another in a cycle was a backend panic (`W0001`) for a program the checker accepted. It is now the type-checker
error **T0235** (`wire '<W>' has a dependency cycle: a -> b -> a`, at the first binding of the cycle; `typechecker_wire.l`, reject
corpus case `wire_dependency_cycle`), so the backends' sorts cannot meet one: their panic is an internal error naming T0235.
`Tir.Verify` also enforces that a member's `XGlobal` appears only inside the initialisers of its own wire (`wire-member-read`), so no
pass or codec that treats a global as a module value (Mono instance collection, the interface codec, native lowering) can meet one.

## Why not desugaring

It needs a TIR notion of a static field and of a generated function that is not a source function, and it changes the registry both
backends use to resolve `IoWire` calls (`<Wire>.<member>` to a static of the wire class), so the class shape and the ABI would
move. A `TWireDecl` keeps both unchanged and is data, so a `pub wire` template can later be written into the package interface
as a `TWireDecl` with its parameters (D1186) with no redesign.

## Consequences

The JVM (D1444) and MSIL (D1445) slices lower the initialisers from the TIR and report a wire whose initialiser would need the AST
lowering; native wires (D1446) follow or are filed with a plan. The package interface does not carry wires yet (it ignores the
field).
