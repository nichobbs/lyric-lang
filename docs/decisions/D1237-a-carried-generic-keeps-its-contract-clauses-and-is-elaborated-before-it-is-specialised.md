# D1237: a carried generic keeps its contract clauses, and the provider elaborates them before the body is specialised (docs/70 phase 3c part 12)

**Status:** accepted; implemented. Found by 4c part 11 when it adopted `pipeCarriedProvider` on MSIL and `generic_contract_cross_package` failed: a restored generic specialised from a carried body lost its `requires:` and `ensures:`.

## Decision

Two things dropped the clauses. `readCarriedBody` built the `TFnDecl` with no `preconds` or `postconds`, although the interface declaration carries its contract (`IfContracts`); and `pipeContractsTir` runs before `Tir.Mono`, so an instance made during mono is never elaborated. Both are fixed where the declaration is read and where the provider answers, so every backend gets them:

- `readCarriedBody` places each recorded clause (`placeClause`, the D1170 placement `placeForeignClause` already uses, now free of a build environment): parameter slots become the declaration's parameters, quantifier binders take locals numbered from a base (1400000000) above the body's and below the contract pass's, and the clause text is kept for the violation message. The contract's entries join the body's. A function whose clauses the interface could not record whole (`complete` and `postComplete`) is not carried, so a consumer never asserts fewer clauses than the declaration states. The declaration is `isPublic` and `requiresPublic` when the interface says `pub`.
- `Pipeline.pipeCarriedProvider` runs `TirContracts.elaborateFnWith` on the carried declaration before it hands it to `Tir.Mono` (new parameters `contracts` and `releaseElided`, the build's policy, as `pipeContractsTir` takes them), so the instances copy a body that already asserts the clauses, as an instance of the bundle's own generic does. The public-boundary invariant checks of D507 are not applied to a carried body (no boundary context outside a bundle): an invariant type crossing a carried generic's boundary is not checked, tracked in the issue linked from the PR.

## Verification

`tir_mono_self_test.l`: over real interface bytes, an instance of a carried generic with a quantifier `requires:` and an `ensures:` has two asserts, a release build keeps the `pub` requires only, a build with contracts off has none; the output verifies.

## The declarations a carried body names

A carried body names declarations of a package the bundle does not hold (a hidden non-generic helper it calls, a non-generic type of the dependency). `Tir.Mono` kept their entries in its working table for the body's types but left them out of the output, so `verifyMonoBundle` reported a call of the helper as "callee symbol not defined by any loaded package" (4c part 12's `viaHidden` repro) and a backend found no signature for it. The non-generic entries a carried body brought now go into the instances package's symbols (`MCtx.carriedEntries`); generic ones are replaced by their instances as before. Test: `tir_mono_self_test.l`, a carried body calling a hidden `Int -> Int` verifies clean.
