# D1490: the bridge reruns a build with the exact state-machine field counts the typed IR needs (docs/70 phase 4c part 32)

**Status:** accepted; implemented. Resolves the "more state-machine fields than Pass 1 predicted" class of #10044.

## Context

`addPackageTokens` (Pass 1) predicts the number of FieldDef rows of each `async func` state-machine class from the AST (`countSmFieldsMsil`: two fixed fields, the parameters, one awaiter per distinct task type and the named locals), because every later type's FieldDef tokens are numeric and depend on it. The typed-IR lowering of `MoveNext` keeps every slot live across a suspension (a loop keeps its locals, pattern bindings and lowering temporaries) and one awaiter field per await site, and cannot grow the class afterwards. `msAwaitTask` of `lyric-search` needs 34 fields where the pre-scan predicts 19, so the function stayed on the AST path as a fallback and, under strict mode for every package (D1404), was the error `I0004`.

Placing the state-machine classes after every other type (so that their size shifts nothing) was examined and is not a local change: the rows are bundle-sequential across all packages, and the end region of `__TirInstances` and the closure classes reserves its MethodDef tokens against the total of the packages' own rows. A Pass-1 dry run of the typed-IR lowering is not possible either, since the tokens it needs are being assigned by Pass 1.

## Decision

The typed-IR field count does not depend on the prediction, so the bridge finds it by running the build again. A pass that finds a state machine to need more fields than predicted records the exact count (`CodegenCtx.smNeeded`), keeps that function on its AST path for the pass (which fits the prediction) and, when the bridge will run another pass, reports no fallback. The bridge entry points (`compileToMsilWithVersion`, `compileProjectToMsilWithRestoredAndVersionDiag`) add the counts to a hint map after the pass (`smHandOffMsil`) and run the build again while the hints grew, at most three passes; the next pass predicts `max(pre-scan, hint)` and `synthesizeAsyncSmPhaseBMsil` pads the class up to it as it always has. A count that still exceeds the prediction on the last pass is the strict refusal it was, naming the function. The second pass has every count, so a build runs twice at most in practice, and only when a function overflowed. In the pass that finds an overflow the typed body is kept (no AST lowering is needed for it), the class is left as large as it is and the pass writes no output, so nothing in it depends on the AST path. A hint is keyed `<package>.<function>/<parameter count>`, the key of the prediction it raises (one function of a name and arity per package, T0001).

Cost: `lyric-search` with `--features meilisearch` (the case that found it) builds in 11.6 s with the rerun and 9.6 s with `LYRIC_MSIL_TIR_STRICT=0`; a build with no overflow runs once and costs nothing. A rerun repeats the whole compile because the bridge entry points are whole-bundle functions.

## Verification

`scripts/ci/msil-via-tir/async_fields_exceed.l` (in `msil-via-tir-e2e.sh`): an `async func` with a loop, many locals and a match across an await lowers from the typed IR with no fallback and prints what the AST build prints; `lyric-search` builds for both backends under strict mode.
