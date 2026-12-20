# D1290: a generic instance follows the contract policy of the package it is placed in; the MSIL bridge passes the policy per package (docs/70 phase 4c part 15)

**Status:** accepted; implemented. Extends D1237 (a carried generic is elaborated before it is specialised) and D1210/D1213 (an instance specialised from a carried body lives in the consumer). Coordinator ruling of 2026-12-09 10:45.

## Problem

`msilBundleTir` ran the contract pass with one global policy (`pipeContractsTir(interner, packages, contracts)`) and gave a unit `contractsElaborated = not releaseElided`. A release-elided package (book chapter 17, section 17.4: no `ensures:`, no `requires:` of a member that is not part of a public boundary) therefore refused every function that has clauses (`a function with contracts`, which stays on the AST path), and an instance placed in such a package kept the asserts of the package that declared its generic: `Std.Sort::sort[String]`, `[IfDecl]`, `[IfBuiltAgainst]` in `Lyric.Iface` and five callers, and every carried instance of a restored generic.

## Decision

- **Per package.** The MSIL bridge passes `pipeContractsTir` a policy map, as the JVM and native bridges already do (the function already takes `releaseElided: Map[String, Bool]`): each project package follows `releaseElided[pkg]`. Every unit is then `contractsElaborated = true`: a release-elided package's functions carry the release asserts and lower from TIR instead of falling back.
- **Where an instance lives is whose policy it follows.** An instance of a generic of a package of the bundle lives in that package (`Tir.Mono.instancesByPackage`), so the pass over the generic already applies the right policy. The instances of a generic of a dependency compiled elsewhere (`Std.Sort.sort`) live in the build's first package (`adoptive`, as the AST copies do): the standard library packages the bundle reads take the first package's policy in the map, so the instance is elaborated as that package's own function would be.
- **Carried instances.** An instance specialised from a restored package's carried body lives in the package that first asked for it (`carriedHome`, D1211). The carried-body provider is now asked `(SymbolId, String)`: the symbol and the asking package (`Tir.Mono` knows it, `MCtx.fnPkg`), and `Pipeline.pipeCarriedProvider` takes `releaseByConsumer: Map[String, Bool]` beside the existing `releaseElided: Bool`, elaborating the carried declaration (`elaborateCarried`) with the asking package's policy. A restored generic's `ensures:` is therefore not checked in a release-elided consumer and is in a debug one; its `requires:` stays when the declaration is `pub`, as the release policy has it. Caller-side `requires:` checks are the caller's and unchanged.
- The JVM and native bridges are unchanged: `releaseByConsumer` defaults to empty.

## The AST path

The AST lowering of a restored generic's copy on dotnet kept the library's `ensures:` in a release build of the consumer (`lyric build --release` of a project that calls `RelLib.checked[T]`: `PostconditionViolated` from `RelApp.Program.checked__String`), while the AST path on the JVM elides it and the release policy says it is not checked. The typed IR follows the policy and the JVM; the dotnet AST copy was the outlier. `release-contracts-e2e.sh` now builds a library and a consumer both ways on dotnet and the JVM and pins both behaviours.

## Verification

`scripts/ci/release-contracts-e2e.sh` (`BUILD_CONFIG=Release`, dotnet and jvm): the carried generic's `ensures:` panics in a debug build of the consumer and is not checked in a release build, where the `pub` generic's `requires:` still is. `tir_mono_self_test.l` follows the provider's new signature.
