# D1250: the interface producer records each type's `invariant:` clauses, built in member scope (docs/70 §9.2)

Status: accepted (docs/70 phase 6b part 2, slice 2). Completes D1217, which added the model and codec.

- `Lyric.Tir.Build.buildPackageInvariants(ctx, tbl, file): Map[String, IfInvariants]` builds the `invariant:` clauses of every record, exposed record, opaque and protected type of the package, keyed by the type's DefPath key, and `Lyric.IfaceBuild.buildIface` puts each entry on the type's declaration (`IfDecl.invariants`).
- The clauses are built as a protected type's member builds them (D509, `buildInvariantClause`): the type's value is the `self` local (a protected type's receiver) and its fields are read by their bare names. A synthetic function with no body carries the receiver and the clauses through `buildFnContractsDecl`, so the clause builder is the one the AST-free path already uses; `selfLocal` is the builder's id of `self`, written as slot 0.
- A clause the interface codec cannot record (`contractCarriable` false) or the builder cannot build leaves the entry `complete = false`, so a consumer keeps the AST path for the type (never reads a missing clause as an absent one). A type that declares no invariant has an empty complete entry. A generic type's clauses are not recorded (`complete = false`, or empty and complete when it declares none): their receiver names the owner's type parameters, which the consumer's builder supplies; recording them is a follow-up with the carried-generic consumer (3c part 12, D1238).
- Private types are covered too (the map is by key, so a hidden type a carried body names, D1176, reads its entry).

Covered by `iface_build_self_test.l` (a record with two clauses, a type with none, a protected type, a generic type, and the round trip through the codec).
