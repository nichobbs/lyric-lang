# D1467: native project builds take the entry `main` from the first listed package that declares one (#10026)

**Status:** accepted; implemented.

## Context

A native project build lowers every package as one program, in dependency order since D1346 and D1459. The C `main` was synthesised from the first package in that order that declares `main`, so a library the entry imports and that declares its own `main` was lowered first and became the program entry. `lyric test --target native` of such a project ran the library's `main` in place of the synthesised test runner and reported "0 passed, 1 failed" with no diagnostic. dotnet and the JVM select the entry positionally (the first package in the manifest that declares `main`, #2885), so the same project passed there.

## Decision

- `compileProjectToNativeWithShape` picks the entry as the package declaring a top-level `main` with the lowest position in the manifest's package list (`pipeDependencyOrder` returns original indices, so the position survives the reordering). Checking and lowering stay in dependency order.
- A `main` in any other package keeps its package-qualified symbol (`<Package>.main`), so it is an ordinary function that other packages can call, as on dotnet and the JVM.
- `lyric build`, `lyric run` and `lyric test` share this path, so all three follow the same rule.
- `test-package-order-e2e.sh` no longer skips native for the library-declares-main variants and calls the library's `main` from the entry's test.
