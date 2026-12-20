# D1534: a typed `pub val` of a restored dotnet package is read as a static field of its host class (#9071)

**Status:** accepted; implemented. Completes the `pub val` half of #9071 (the method-syntax half was D1530).

## Problem

A package's contract metadata carried only the `pub val`s whose initialiser is an integer literal (they are inlined at the consumer). Any other `pub val` (a string, a wider literal, a computed value) was absent from the synthesised source of a restored dependency, so a dependent package reading it got `T0020 unknown name`, and a test module fell back to compiling with the library. JVM and native compile dependencies from source and were not affected.

## Decision

- **Contract.** A `pub val` with a declared type, no annotations (`@asyncLocal` is not exported) and an initialiser that is not an inlinable literal is carried as `pub val NAME: T = panic("restored")`. The consumer's checker sees the name and type; the initialiser is a placeholder (`panic` has type `Never`) and is never lowered. A `val` with no declared type is still not exported (the contract is written from the AST, which has no inferred type), so it stays `T0020` for a restored consumer.
- **MSIL.** The producer already emits the value as a public static field of its host class, named as the `val` (D1346). The consumer registers a MemberRef to that field (`registerRestoredRuntimeVal`) under the `Pkg.NAME` key `staticValTokens` reads, and `Msil.TirLower.lowerGlobal` emits `ldsfld` through it. A restored `val` whose initialiser is a call is the placeholder; the literal forms keep their inlining. `Std.*` packages are not registered (their consumers compile from source).

## Verification

`restored-dependency-codegen-e2e.sh`, case `pubval`, on dotnet and the JVM, as a restored dependency and as a sibling package: a string, a value computed by a private function, a `ULong` beyond `Int`, and an inlined `Int`.
