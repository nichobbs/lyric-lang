# D1278 - the MSIL TIR lowering narrows erased collection results (correcting D1277) and guards or-pattern slot reuse

**Status:** accepted; implemented (docs/70 phase 4c part 14). Corrects D1277's collection rule, found by `ilverify-required` on #9881 (`Lyric.Cli.Program::parseDtsFunctions`: `StackUnexpected`, found `object`, expected `List<object>`).

## Decision

- D1277 made a `List` or `Map` agree with an erased `object` slot in `slotTyAgrees`, which the call-result check shares: a callee result registered as `object` and typed `List[(String, String)]` then needed no `castclass`, and an `object` stayed on the stack where a `List` was expected. The rule now covers arguments only (`erasedParamTakes`); a result is narrowed (`narrowableErasedResult`), as D1277 also said.
- An or-pattern alternative that binds a local already declared by an earlier alternative stores into the same slot only when the slot has the type the alternative gives it; otherwise the function stays on the AST path (the typed IR guarantees equal types, so this guards a future gap).

## Verification

`make ilverify` (the compiler closure and the 95 consumer self-tests, 0 errors); `msil-via-tir-e2e.sh`.
