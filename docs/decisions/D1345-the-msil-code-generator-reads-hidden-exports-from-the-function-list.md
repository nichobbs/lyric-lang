# D1345: the MSIL code generator reads hidden exports from the function list (docs/70 phase 4c part 17, D1304 stage 3)

**Status:** accepted; implemented. First consumer of `Lyric.Pipeline.pipeFunctionList` (D1331).

## Decision

`Msil.Bridge.msilBundleTir` runs `pipeFunctionList` over the monomorphised bundle and gives each unit `hiddenFns`: whether each top-level function of the package is a hidden export (`[LyricHidden]`, D1205), by `name/arity`. With the TIR lowering requested, `hiddenExportMsil` (`Msil.Codegen`) answers from that map for the marker, the attribute class and its constructor row (`packageHasHiddenExportMsil`, `markHiddenExportMsil`), and from the AST rule (`hiddenExportDeclMsil`) for a function the list does not have. A function on which the list and the AST rule disagree is a census fallback ("a hidden export on which the function list and the AST rule disagree"), so strict mode names it; the AST rule goes with the AST walk.

`TFnDecl` gains `isInternal` (the builder sets it from `internal`, `Tir.Mono` and `Tir.Contracts` carry it): the AST rule never marks an `internal` function (`Std.Tls`'s raw-handle accessors), the typed IR knew only `isPublic`, and the first run of the disagreement check named the two accessors. The list's hidden rule is now not `pub`, not `internal`, not `main`, not a `__` helper, not annotated, not async and not an extern.

## Verification

`tir_mono_self_test.l` adds the list's cases for a member of an `impl` and for a function the pass added without an instance row (`tirOnly`, the structural equality of a record). The stdlib bundle and the compiler closure build under strict mode with no disagreement, and `private-helper-carry-e2e.sh` (hidden exports called across assemblies) passes.
