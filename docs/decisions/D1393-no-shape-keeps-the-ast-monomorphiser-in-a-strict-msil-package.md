# D1393: no shape keeps the AST monomorphiser in a strict MSIL package (docs/70 phase 4c part 21)

**Status:** accepted; implemented. Extends D1383 (a strict package skips the AST monomorphiser by default) and removes its `astOnlyShapesMsil` predicate; follows D1391 (async generic instances) and D1392 (protected members from TIR).

## Decision

D1383 kept the AST monomorphiser for a file that declares a `protected` type or an `async` generic function, the two shapes the typed IR did not yet lower on MSIL. D1391 gave an async generic instance a state machine of its own and D1392 lowers the members of a protected type from TIR, so neither needs the AST copies any more: `astOnlyShapesMsil` is deleted and `skipAstMonoMsil` is `pipeSkipsAstMono` alone (a strict package skips the AST monomorphiser). `lyric-ui` (protected types, lambdas calling generics) builds in strict mode, as every library does that builds without it (`msil-skip-ast-mono-e2e.sh`).

## The #1939 diagnostic stays

The un-annotated lambda parameter refusal of #1939 (`mq.l`'s `consume(timeoutMs, { m -> record(slot, m) })`) lowers from the typed IR: the checker typed `m`, and `lyric-conformance` builds in strict mode with every function lowered from TIR. The refusal is reported as a diagnostic by the AST lowering of the function's dead body (D1383), which still runs first and is dropped when the typed IR took the function. It goes with that AST lowering (#8613), not before: nothing short of not lowering a TIR-taken body from the AST removes the case.

## Verification

`msil-skip-ast-mono-e2e.sh` (every `lyric-*` manifest builds in strict mode that builds without it, the project and restored e2e scripts in strict mode), `msil-via-tir-e2e.sh`, the census and the library tests.
