# D1391: an async generic instance with no AST copy is a state machine synthesised from its typed declaration (docs/70 phase 4c part 21)

**Status:** accepted; implemented. Extends D1378 (an instance is the `MoveNext` body of the AST copy that has its types); agreed with 4c part 19 (the AST-mono skip, D1382).

## Problem

D1378 made an instance `Tir.Mono` makes of an async generic the `MoveNext` body of the AST copy of the generic (`identity__Int`), and a call of the instance a call of that copy's kickoff. That ties async generics to the AST monomorphiser: a package that skips it (`pipeSkipsAstMono`, `LYRIC_MSIL_SKIP_AST_MONO`) has no copy, so the instance has no state-machine class and its callers fall back to a function that does not exist.

## Decision

`tirInstancesMsil` joins an async instance to an AST copy when exactly one has its types (D1378, unchanged: while the AST monomorphiser runs, the instance and the copy are one function). When none does, the instance is a candidate of its own (`TirInstCand.asyncSm`): its kickoff, state-machine class and `MoveNext` are synthesised from its `TFnDecl` by the same `synthesizeAsyncSmPhaseBMsil` the AST functions use, which now reads the types of its parameters and result and the name of its class from an `AsyncInstShape` when there is no AST declaration (an instance has no AST body, so a `MoveNext` the TIR lowering refuses is a census fallback, never a silent AST body).

Row allocation needs no prediction: the kickoffs are methods of `<home>.__TirInstances` at the rows `tirInstancesMsil` already reserves (`base + k` in `alive` order), and the state-machine classes (`MPRecord` and `MPImpl`) follow every `__TirInstances` method, so no row a package's own `addPackageTokens` predicted, and no row a caller was given, moves. Every field, method and implementation reference inside the class is by name. The candidates are lowered in the same fixpoint as the plain instances: a state machine whose `MoveNext` refuses is dropped and the tokens of the rest are renumbered and lowered again. An async instance with an `out` or `inout` parameter is a counted fallback.

## Verification

`scripts/ci/msil-via-tir/async_generic_more.l` (8 of 8: two type parameters, a `Unit` result, a record argument, an await in a loop) and the project `async_generic_skip/`, built with and without `LYRIC_MSIL_SKIP_AST_MONO=1` in `msil-via-tir-e2e.sh`: identical output, 8 of 8 lowered from TIR, and no `pairOf__...` AST copy in the skipped build. The skipped build passes ilverify.
