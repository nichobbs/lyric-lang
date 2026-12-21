# D1539: MSIL emits a class for each record type `Tir.Mono` makes at a layout-divergent argument (docs/70 phase 4c, #10207, PR 3a)

**Status:** accepted. Implements the MSIL half of D1525 for records; unions, the JVM (D1540) and cross-package use (T0243) follow. D1525 named this lowering D1537, which was renumbered to D1539 on an id clash.

## Problem

D1525 made `Box[UInt]` a type of its own in the monomorphiser, but no backend emitted it, so a direct call, a call through an interface and an interpolation of a `Box[UInt]` still disagreed on dotnet: `Box[UInt]` and `Box[Int]` are one reified CLR type `Box<int>`, and an `impl` member reached through an interface is dispatched by the runtime class, which does not tell a `UInt` from an `Int`.

## Decision

1. **MSIL asks for the instances.** `pipeMonoTirOwnParams` (the one MSIL entry) calls `monoBundleFunctionsOnlyLayout` with `ownParams = true` and `unions = false`. The new `unions` argument keeps a layout-sensitive generic union one erased type until the backend emits instance unions (PR 3b); records are instanced.
2. **The bridge hands the types over.** `MsilTirBundle.typeInsts` holds each instance record entry with the package whose class holds it (`TirMono.instancesByPackage`, so an instance of a dependency's generic lives in the build's adoptive package, as its functions do), and the interface-method name of each instance `impl` member.
3. **`tirInstancesMsil` emits the classes.** Each instance record is the class `<home>.<Type>[<args>]` (`App.Box[UInt]`; `.` in the arguments is `~`, `::` is `~~`), emitted right after the `__TirInstances` methods so its rows are predicted: fields in declaration order (`initonly` unless the field is `var` or the build's field-lock audit excludes its name), a field-parameterised constructor, the structural `Equals` and `GetHashCode` of a record of immutable fields, and, for each `impl` of a closed non-generic interface whose target is the instance, a method of the interface slot's name that calls the instance of the member `Tir.Mono` made, with the `InterfaceImpl` row. The constructor and field tokens are registered with every unit's lowering before any body is lowered and renumbered in each round of the existing fixpoint, so a body that constructs or reads an instance links to its rows.
4. **No silent skips.** An instance whose fields have no MSIL type, that is not a plain record, whose `impl` is of a generic interface (deferred by D1525), has a member the typed IR did not lower, an `out`/`inout` parameter, or a signature other than the interface slot's is counted in the census as a fallback (the strict build error `I0004`), never emitted half-wired.

## Known limits (tracked, not hidden)

- Unions are PR 3b. A sensitive union at a divergent argument stays one erased type (today's behaviour).
- A `ref record` of immutable fields compares by identity in the AST declaration, but the typed IR does not carry the marker, so an instance of one gets the structural `Equals` of a value record. The marker needs to reach `TSymEntry` first.
- A generic `impl[T] Conv[T] for P` beside a closed `Conv[UInt]` is not covered by T0244 (D1525 follow-up).

## Verification

`scripts/ci/msil-via-tir/layoutimpl.l` (the issue's program, `msil-via-tir-e2e.sh`, 5 of 5 functions from TIR): a direct call, a call through the interface and the `ULong` maximum print `<3000000000>`, `<3000000000>` and `<18446744073709551615>` (they printed `<-1294967296>`, `<-1294967296>` and `<-1>`), and `Box[Int]` still prints `<7>` both ways; the same program in `native-via-tir-e2e.sh` prints the same text. `layoutmember.l` is unchanged in output (one more instance function in its census).
