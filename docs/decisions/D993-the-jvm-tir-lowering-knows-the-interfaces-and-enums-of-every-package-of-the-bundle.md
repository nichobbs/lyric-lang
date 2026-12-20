# D993 - The JVM TIR lowering knows the interfaces and enums of every package of the bundle (docs/70 phase 4b, slice 30)

**Status:** accepted and implemented.

## Context

The lowering's `isInterface` and `isEnum` lookups were built from the unit's own file, so a parameter, result or local of an interface or enum declared in another package (`Std.Http::HttpClient`, `Std.Http::HttpMethod`) had no JVM type and sent its function to the AST path. The code generator already seeds a bundle-wide table of declared type names (`collectFileDeclaredTypeFqns`), but it is keyed by the bare name, so two packages that declare the same name cannot be told apart.

## Decision

1. **`collectFileDeclaredTypeFqns` also records `~ifaceK~<Pkg>.<Name>` for every non-generic interface and `~enumK~<Pkg>.<Name>` for every enum**, keyed by the package as well as the name. A name declared in two packages therefore gives two keys, never a wrong class.
2. **The TIR lookups are the unit's own set plus the classes those keys name** (`seededKindClasses`), so `jvmTyOf` maps an interface or enum of any package of the bundle to its class. A generic interface is still not seeded (it erases to `Object`, D860 to D869).

## Tests

`scripts/ci/jvm-via-tir/kinds.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: `HttpClient` and `HttpMethod` as parameters and results.
