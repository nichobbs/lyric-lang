# The MSIL AST body lowering is deleted (D1527)

Step 5 of the MSIL AST deletion (docs/70 §13, phase 4c). `Msil.Codegen` no longer has an expression, statement, pattern, call, match, loop or closure lowering of the AST: `codegen.l` goes from 57,938 to about 29,000 lines and `bridge.l` loses the rerun of D1490 and four unused entry points. Every body is the typed IR's; a function, member, wire, state machine or module value it does not lower is `I0004`, and nothing falls back.

What changed besides the deletion: the state-machine and generator classes of plain `async` functions are queued (`deferClassItemsMsil`) and the bridge appends them after the instance and closure classes (`drainDeferredClassItemsMsil`), so Pass 1 predicts no field or method row for them and the prediction, the padding and the rerun are gone; lambdas, function-value thunks and lambda-default thunks are not lifted (the typed IR builds them); the `lyric test` scan for the AST lowering's unresolved-call stub is deleted.

Coverage: `scripts/ci/msil-via-tir-e2e.sh` and the other `msil-via-tir-*` scripts, the compiler self-test shards, the restored and consumer-project e2e scripts, `ilverify-selfhosted.sh` and `verify-reproducible-emit.sh`. The two self-tests that fed synthetic types to the AST lowering's guards were deleted with it.

Open: step 6 (the AST-mono inputs on MSIL) and step 7 (registries built from the typed IR, `generic_carry.l`).
