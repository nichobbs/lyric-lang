# D936: the JVM lowering reads the symbols of dependencies through the interner and the code generator's registry (docs/70 phase 4b, slice 5)

Status: accepted; shipped. Slice 5 of the plan of D930.

## Decision

1. **One interner per user package build.** With `--via-tir` the bridge creates a `DefPathInterner` and checks the user package with it (`MiddleEndOptions.sharedInterner`, as the native bridge does), so every symbol the check meets, a dependency's included, has a DefPath key. The unit hands the lowering `keyOf`, a closure over it; the unit's own `names` table is asked first.

2. **Unions of other packages.** The built package's `symbols` carry the entry of every declaration its bodies reach (`PackageBuild`'s documentation), so the case entries of `Option` and `Result` are there: the case symbols of a union are read from each case entry's result type (`unionCasesOf`) as well as from the unit's own case table. The class names come from the key (`Std.Core::Option::Some` is `Std/Core/Option$Some`) and the layout from the same `caseFields` registry the AST lowering reads, which holds every bundled package.

3. **Functions of other packages** are called by `<jvm package path>/<name>` through the code generator's `JvmFuncSig` registry, with the parameter count of the key as the guard (the registry holds one signature per name). The argument types are adapted to the registered descriptor and a mismatch of primitives is a fallback.

4. **The JVM type of an expression** is its type's, except that a `CvErase` marker leaves a boxed `Object` (`exprJvmTy`), which the storage into an erased slot is checked against.

Not covered: records of other packages (a protected type carries fields like a record and cannot be told apart from the unit's TIR alone), generic function instances, and every call into the host collections.

## Verification

`scripts/ci/jvm-via-tir/xpkg.l` builds and matches `Some`, `None`, `Ok` and `Err` of `Std.Core` with `Int` and `String` payloads; `jvm-via-tir-e2e.sh` compares both builds and requires every function lowered from TIR. The unions fixture's erased-payload case failed before `exprJvmTy` and is its regression test.
