# D1596: the middle end no longer rewrites function bodies on the AST (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1595 (#8613).

## Context

Every backend lowers function bodies from the typed IR, which is built before the AST rewrites run. `pipeCheckAndMono` still ran the contract elaborator and several body rewrites over the file it returns, whose bodies no backend lowers.

## Decision

- Deleted from `pipeCheckAndMono`: the contract elaborator, `Lyric.SelfFields` resolution, `stripMethodTypeApps`, `qualifySharedCaseReads`, `endUnitLambdasInUnit`, `rewriteDottedGenericCalls`, `spellLambdaGenericCallTypeArgs` and `qualifyEnumCasePatterns`.
- Kept: `normalizeDeclarations` (unit aliases, protected `impl` merge), which changes declarations, `renameByRefReceivers`, array lengths, value record and union marking, and generic item removal.
- Native reachability reads the typed IR for what elaboration added to the AST: invariant boundary checkers and clauses an `impl` method inherits from its interface (`tirCalleeRoots`).
- `elaborateFunctionOwned` stays for the weaver's aspect contracts.
- The body rewrites in `pipeCheckFront` (range, overflow, invariant, distinct, record, array, show and covariant lowering) are not changed here.

## Checker tables

With the body rewrites gone, these `SymbolTable` tables had no reader and are deleted, with their recording code: `lambdaUnitSites`, `dottedGenericCallSites` (and the `DottedGenericCall` record), `enumCasePatternSites`, `qualifiedCaseReads`, `typeArgCalleeSites` and `casePatternSites`. The unused `invariantBoundaryTypes` function is deleted too.

`genericCallTypeArgSites` is kept: the checker reads it to decide whether a call with unsolved type arguments has been fixed (`unsolvedCallFixed`, `recordExpectedSolution`, `recordReceiverCallSolution`).

Removed from `typechecker_self_test.l`:

- The four `typeArgCalleeSites.count` assertions in the explicit-type-argument test (`taCr`, `ixCr`, `ownCr`, `impCr`); the test and its other assertions remain.
- The test "a lambda's Unit result is recorded only while every check agrees (#8299)" and its helper `unitSiteState`, whose subject was `lambdaUnitSites`.
