# D1492: a restored dot-named generic function carries its body under the key its interface declares it by (docs/70 phase 4c part 34)

**Status:** accepted; implemented. Follows D173, D1175, D1211, D1487.

## Context

A consumer calls a method of a value-generic record or union of a restored package (`v.total()` on a `Vec[3]` of a dependency built to a DLL) through a function the checker names after the record: `func Vec.total[N: Nat](self: in Vec[N])` (D173; `hoistValueRecordMethods`). The same shape is any function written `func Foo.pick[T](self: in Foo, ..)`. In strict mode the application did not build: "T0123 unresolved call to 'Vec.total' imported as 'VgLib.Vec.total'" from the dead AST body, and "I0004 a call of a generic function: VgLib::Vec.total(Vec[N])" from the typed IR (`value-generic-record-e2e.sh`, red under `LYRIC_MSIL_TIR_STRICT=1` and on #10150). A restored dot-named generic function that is not value-generic failed the same way.

The cause is a key mismatch, not a missing lowering. The checker and every call name the function `Pkg::Vec.total(Vec[N])` (one DefPath segment, the dot inside it). The interface writer declares it as the method `Pkg::Vec::total(Vec[N])` of `Vec` (two segments). The body (`buildPackageBodies`) and the clauses (`buildPackageContracts`) are built from the function's symbol, so they were recorded under the function key, and the interface lookup `defPathKey(d.path)` never found them: no dot-named generic function of any package ever carried a body, `Tir.Mono` found none to specialise (D1211), and the call stayed generic. Nothing in the lowering of value-generic types was missing: `Tir.Mono` substitutes the lengths of an instance as it does for a function of the bundle (D500 item 4), so a consumer may specialise at any length, including one the declaring package never used.

## Decision

1. **The writer records the body and the clauses of a dot-named generic function under the declaration's key too** (`declareDottedBodies` in `iface_build/ifacebuild_walk.l`, over `dottedToMemberKey`). The clauses are recorded only with a body, so a carried function never has fewer clauses than it declares (D1237).
2. **The reader resolves a dot-named callee key to that declaration as a function of its own** (`readCarriedBody`, `dottedToMemberKey`): the interface declares it as a method, but all its type parameters are its own, it has no owner parameters and no implicit receiver, and its declared signature (written over the method path's parameters) is renumbered onto the function's symbol, which the body, the clauses and every call name.
3. **A body that reads a field of an opaque type of its package is not carried.** The representation of an opaque type is private to the declaring assembly on dotnet (#8187), so a consumer's specialisation cannot read it. Such a function keeps the behaviour it had before this decision (the AST path's T0167); `generic-opaque-restored-e2e.sh` pins it. (A non-dot-named generic function with the same shape is stopped by `Tir.Mono` as M0007 today; aligning it is separate.)
4. No diagnostic is added and none is needed: the specification lets a consumer instantiate a value-generic function at any length (D173 item 1), so the case "the consumer creates a length the dependency did not" is the same specialisation as any other.

## Verification

- `scripts/ci/msil-via-tir-restored-valuegeneric-e2e.sh` (new, registered in `compiler-self-tests-batch.sh`): a library with `Vec[N]` (three methods, one calling another, and `Vec.at` with `requires: i >= 0`), `Path[N]` and `Flag.pick[T]`, built on its own; the application calls them at lengths 2 and 3 and at two instantiations of `pick`, built strict with no fallback, prints the AST build's output and the expected `9 2 18`, `6 3 12`, `3`, `2 3`, `3x`; with a negative index the carried precondition stops the program.
- `value-generic-record-e2e.sh` passes on dotnet (with and without `LYRIC_MSIL_TIR_STRICT=1`), the JVM and native.
