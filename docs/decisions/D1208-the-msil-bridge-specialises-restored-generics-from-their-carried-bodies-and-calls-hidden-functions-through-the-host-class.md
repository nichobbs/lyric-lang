# D1208 - the MSIL bridge specialises the generics of restored packages from their carried bodies (`pipeCarriedProvider`) and calls their hidden functions through the declaring package's host class

**Status:** accepted; implemented (docs/70 phase 4c part 13). Follows D1232 (the provider), D1237 (carried contracts), D1238 (carried invariant boundaries), D1205 (hidden exports) and D1176 (hidden entries of the interface).

## Decision

`msilBundleTir` takes the build's `DepDefaults` and, when any restored package registered an interface, monomorphises through `Tir.Mono.monoBundleCarried` with `pipeCarriedProvider(dep, interner, hiddenEmitted = true, heldBack, contracts, releaseElided)`. A generic of a restored package is specialised in the consumer from the body its interface carries, with the contract clauses elaborated before it is specialised (D1237) and the boundary invariant checks written in the consumer (D1238); the instances land in the consumer's `__TirInstances` and a checker is placed by `instancesByPackage`.

Every middle-end options record of the dotnet bridge sets `hiddenEmitted`: a package emits each non-`pub` function public under its own name, marked `[LyricHidden]` (D1205), so a carried body that reaches a private function of its declaring package is complete and the provider holds nothing back for it. The code generator knows those functions of a restored package from the interface's hidden entries: `pipeHiddenFunctions(dep, package)` reads them (`IfaceItems.hiddenFunctionDeclsOfBytes`, D1176) and `registerRestoredMembers` registers each like any other function of the package (`cctx.restoredHiddenFuncs`), so the lowering emits a `MemberRef` to the declaring package's host class.

The consequence for the old rule: a private helper that reads module-level state is no longer a T0123 on dotnet. The carried body calls the one helper of the declaring package, which holds the one instance of the state. The JVM keeps T0123 until its own adoption (D1248, #9848); `private-helper-carry-e2e.sh` pins both.

`generic_carry.l` (the AST path's textual copy of private helpers) stays until the JVM adopts the provider and the MSIL AST lowering is deleted: its copies are still emitted beside the TIR instances ("no TIR body" instances, covered by a `Tir.Mono` instance in the census).

## Verification

`private-helper-carry-e2e.sh` on both targets: the four helper cases, an invariant-boundary leg (a carried generic whose private helper returns a wallet that breaks `balance >= 0` panics with the invariant in the consumer), and the module-state helper (dotnet calls it through its host class). `generic_contract_cross_package` on both targets. The carried census of the carry fixtures: every generic specialised from a carried body, none held back. The library suites pass with the default lowering and with `LYRIC_MSIL_VIA_TIR=0`.
