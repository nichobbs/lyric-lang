# D987: the bundled packages are lowered from their own TIR on the JVM (docs/70 phase 4b, slice 24)

Status: accepted; shipped for each package on its own. Slice 24 of the plan of D930, the first half of step 4 (dependencies).

## Decision

Until now `--via-tir` built TIR for the user's package only, so the standard library and every dependency in the bundle (the JAR carries them all) stayed on the AST lowering whole, and the census said nothing about them. A default flip and the deletion of the AST lowering need every package of the bundle on TIR, so each bundled package is now treated like the user's: the middle end builds its TIR beside the checked AST (`tirOut`, `tirInterner`, the shared `runMiddleEnd` parameters), the same passes run over it (`jvmTirUnits`), and its functions that TIR covers are lowered from it, the rest staying on the AST path with the reason counted. A sibling project package follows its manifest's contract and overflow policy; a standard library package always runs its contracts and wraps (D163 applies to user code).

The census of a bundled package is printed apart from the user package's (`jvm via-TIR bundled <package>: N of M functions lowered from TIR` and `  bundled fallback: <package>: <reason> x <count>`), so the fixtures that require the user package to have no fallback are unaffected, and `scripts/ci/jvm-fallback-report.sh` reports the two inventories separately (strict mode counts both).

A package is still a unit of its own: a call of a generic function of another package is a fallback (`a call of a generic function: Std.Core::isSome`), because `Tir.Mono` is given one package at a time. Instantiating across the bundle (the shape native has in `monoTirInputs`) is the next slice of step 4 and what removes the most frequent bundled reason.

## Verification

The JVM self-test sweep, which bundles the stdlib closure into every program, gives identical pass counts with the switch on and off on all files, now with the standard library lowered from TIR wherever it can be. The new bundled inventory is the input of the remaining slices.
