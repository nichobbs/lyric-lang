# D1459: project front ends check packages in dependency order (#10025)

**Status:** accepted; implemented.

## Context

A package's interface, the defaults a call that leaves an argument out takes (D482), is registered once the package has been checked. A package checked before a package it imports therefore saw no carried defaults for that dependency, and its calls were counted (I0002 under `LYRIC_MSIL_TIR_STRICT=1`, #10013). The JVM project front end already visited packages in dependency order (D443) and the native one did through its own copy (D1346); the MSIL one walked the manifest. `lyric test` listed the entry's package first (entry-point selection is positional, #2885) and special-cased a library that declares `main` (#10023).

## Decision

- `Lyric.Pipeline.pipeDependencyOrder(files)` is the one ordering: each package after the project packages it imports, ties in input order. Native's copy moved there.
- The MSIL project front end visits packages in that order and puts every per-package result list back in the manifest's order before the later phases, so positional selection and the parallel lists are unchanged.
- `lyric test` always passes the entry's package first; the `libDeclaresMain` branch is gone. The native `main` collision of #10026 (a whole-program build with a library `main` and the runner's) is not an ordering matter and is unchanged.
- **Import cycles between project packages are not diagnosed**, here or anywhere: a two-package cycle builds on dotnet and the JVM today, and the members of a cycle keep their manifest positions in the order. docs/20's `B0020` was never implemented; its text now says what the compiler does. Making a cycle an error is a separate decision.
- `test-package-order-e2e.sh` builds a manifest that lists a package before its dependency, with and without a library `main` and with defaults left out, on dotnet and the JVM in `ci.yml` and on native in `native-backend-self-tests.sh`.
