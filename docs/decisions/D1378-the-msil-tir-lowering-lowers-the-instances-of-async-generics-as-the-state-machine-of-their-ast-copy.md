# D1378: the MSIL TIR lowering lowers an instance of an async generic as the state machine of its AST copy (docs/70 phase 4c part 20)

**Status:** accepted; implemented. Extends D975 (instances in `__TirInstances`) and D1087 (async state machines); agreed with 4c part 19 (the AST-mono skip).

## Problem

An `async` function is a state-machine class (a kickoff `MethodDef`, a `TypeDef`, its fields and `MoveNext`) whose rows `addPackageTokens` predicts in Pass 1 from the AST declaration. `Tir.Mono`'s instances of an async generic (`identity[Int]`) were placed in `__TirInstances` as plain methods, which cannot be a state machine, so each was dropped with "an async function" and its caller fell back with "an await of a function the code generator does not know". One function of the corpus census (`NC5771.App::identity[Int]`) stayed on the AST path for it.

## Decision

While the AST monomorphiser still makes a copy of the generic for each instantiation (`identity__Int`, with its state machine and its rows), the instance and the copy are one function: `tirInstancesMsil` registers each async, non-generator, non-extern instance (`asyncInstances`) and emits no method for it; the instance is joined to the copy of the same generic (`<generic>__...`) that has its arity, its parameter types and a task of its result type, when exactly one does (`asyncInstCopyKeyMsil`). A call of the instance is a call of that copy's kickoff (`asyncInstCalleeMsil`, through `externOf`), and the copy's `MoveNext` is lowered from the instance's typed declaration (`tirLowerAsyncBodyMsil`, `TirLower.tirTryAsyncInstance`) instead of the AST. An instance with no unique copy is as before (a caller falls back).

This keeps the AST declaration in the loop, so it dies with the AST monomorphiser. **A package with async generics cannot skip AST mono (`pipeSkipsAstMono`) until the state-machine class of an instance is synthesised from its `TFnDecl` with rows allocated from `pipeFunctionList`; that is the follow-up the owner of the switch (4c part 19) must do.**

## Verification

`scripts/ci/msil-via-tir/async_generic_instance.l` (5 of 5 functions from TIR; was 1 of 8): a generic async function called at `Int` (a value type) and `String` (a reference type), and a generic that awaits another. The AST and TIR builds print the same, and `make selfhost-check` ilverifies the emitted assembly.
