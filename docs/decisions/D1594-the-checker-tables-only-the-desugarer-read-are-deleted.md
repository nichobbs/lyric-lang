# D1594: the checker tables only the desugarer read are deleted (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1593 (#8613).

## Context

D1592 and D1593 deleted the AST monomorphiser, its desugarer and the AST hoists. The type checker still computed tables that only those passes read.

## Decision

- Deleted from `SymbolTable`: `argOrderSites`, `propagateFallbackSites`, `callResultTypes`, `ownFuncValueSites`, `funcValueCallSites`, `listLiteralTypeSites`, `tuplePatternBindingSites`, `valueGenericCallSites`, `lambdaParamTypeSites`, and `externHostLoopSites` (its only reader fed `tuplePatternBindingSites`).
- Deleted with them: their records in `Lyric.Parser`, the recording functions, `OpenBindingSite.patSpans`/`patPaths`, and `OpenPropagateOperand` (`openPropagateOperands` now maps to the fallback type alone, which `Lyric.Tir.Build` reads).
- The argument-order walk remains, as `recordArgOrderOperandTypes`, because it records `hoistOperandTypeSites`, which `Lyric.Tir.Build` reads.
- `pipeCheckedDefaults` had one live use, module `val` types (#7777); it is now `pipeCheckedModuleVals` and only annotates them, so `qualifyCheckedCallees` is deleted too. The typed IR supplies every default. (The JVM registry fields that carried defaults were removed by #10418.)
- No diagnostic changes.

## Tests removed

Only assertions on the deleted tables, in `typechecker_self_test.l`; diagnostic assertions stay.

- Table assertions removed from: the two `.toList()` tests and `slice.toList()` (#7665), the native FFI intrinsics test (#7910), the three #7863 sub-tuple tests, the `List` parameter literal test (#8191), the lambda parameter test (#7865), the value-generic length test, the host-loop test (#7809) and the two bracket-literal tests (D-progress-1055), which now only check cleanly.
- Whole tests removed: "an open bracket literal binding records no list literal type site", "a bracket literal in a contract clause is not recorded", "a universal method with the wrong arity stays untyped".
