# D1207: MSIL TIR strict mode fails the build on a refused function that has a TIR body (docs/70 phase 4c, part 11, slice 5)

**Status:** accepted; implemented as an opt-in switch. The MSIL analogue of native's D909 and D1073 (the deletion of the AST path stays open).

## Context

The fallback census of the dotnet corpus is nearly empty. Over the compiler's own self-tests 2433 of 2457 functions lower from TIR and the 24 others are all `no TIR body` (the instances the AST path monomorphises, `isSome__String`, `mapKeys__String__Int`, which `Tir.Mono` will name once the code generator is driven from its instances: 3c part 12's name join). Over fifteen ecosystem libraries 1059 of 1175 lower and 105 of the rest are `no TIR body` or the stubs of those; about ten are real gaps (a host `Func` argument, `Std.Collections.mapEntries` over a map, `newListWithCapacity` as a call, a `Never` function converted to a `Unit` one, `slice[slice[T]]`, one async function). A silent AST fallback hides such a gap from a developer who has nothing to read but the census.

## Decision

`LYRIC_MSIL_TIR_STRICT=1` turns the AST fallback off for every function that has a TIR body: each one the lowering refuses is the error `I0004` ("the TIR lowering refused `f: reason`") and fails the build, naming the function and the construct. A function the TIR has no body for (`no TIR body`, and the stubs of those: `an extern stub: no TIR body`) is exempt, because the AST path is the only emitter of it until phase 5. The switch is off by default (a program the lowering cannot yet cover still builds), is read where the census is printed (`TirLower.strictFailures`, `addTirStrictDiagnosticsMsil`), and `scripts/ci/msil-fallback-census.sh --strict` keeps its meaning of exit 1 on any fallback.

Strict mode on by default, and the deletion of the AST lowering and its inference (the analogue of #9720), need the no-body family gone first: `Tir.Mono.instancesByPackage` driving emission (3c part 12) and, for the stdlib closure, carried bodies (docs/70 phase 5).

## Verification

`msil-via-tir-e2e.sh`: a program whose functions all lower builds under the switch, and `fallbacks.l` (a fixed-size array parameter) fails with `I0004` naming `firstOf`.
