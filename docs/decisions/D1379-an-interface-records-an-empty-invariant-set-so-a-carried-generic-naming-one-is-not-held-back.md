# An interface records an empty invariant set, so a carried generic naming one is not held back (docs/70 phase 5b part 4, D1379)

## Context

A carried generic is held back from `Tir.Mono` when a type its signature or body names does not record its invariants (D1217, D1238): a consumer cannot know the declaring package asserted nothing more. D1256 made a union, an enum and a distinct type record a complete, empty set. An interface did not, so every generic of a restored package with an interface-typed parameter (`pub func runBoth[M](m: in M, sink: in Sink, ...)`) read as `RestoredLib::Sink does not record its invariants` and stayed on the AST specialisation, and so did every function that called it. In `examples/ui-customers` that was `Ui.Host.instance` (a `Program`, a `Step` and an `Outbox`, an interface) and, through it, `startEffects`, `runEffect`, `applyResult`, `guardedEffect`, `emit`, and the application's `listScreen` and `editScreen` (4c17's census, MSIL, ten AST copies with no `Tir.Mono` instance).

## Decision

`buildPackageInvariants` records an empty, complete invariant set for an interface, generic or not, as it does for a union (D1256). An interface has no `invariant:` clause in the grammar, so the record is exact. A package built before the change records none for its interfaces and its generics stay held back until it is rebuilt: the interface format is unchanged, the entry is optional.

## Consequences

`examples/ui-customers` on MSIL lowers 108 of 212 functions from TIR and its census has no fallback but the AST middle end's own copies, each with a `Tir.Mono` instance. Pinned by the interface case in `iface_build_self_test.l`, by `runBoth`/`emitOut` (an interface parameter, called from nested lambdas) in `scripts/ci/msil-via-tir-restored/`, and by the `examples/ui-customers` census check in `msil-via-tir-project-e2e.sh`. The JVM already lowered these: its restored packages are synthesised sources in the build's own registries.
