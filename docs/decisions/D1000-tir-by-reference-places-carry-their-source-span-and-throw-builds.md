# D1000 - A TIR place carries its source span, and the builder builds `throw` (docs/70 phase 3c, #9605, #9606)

**Status:** accepted, implemented in `Lyric.Tir`, `Lyric.Tir.Build` and the passes that rewrite places (docs/70 phase 3c; requested by phase 4a part 16)

## Decision

1. **`TPlace.span`.** `TPlace` gains `span: Span`, defaulted to no source so existing constructions compile. `buildPlace` sets it to the source span of the expression the place was built from: the argument of an `out`/`inout` parameter and the target of an assignment. `Lyric.Tir.Walk`, `Lyric.Tir.Contracts`, `Lyric.Tir.Mono`, `Lyric.Tir.AwaitHoist` and the builder's order-hoisting copy carry it through (`span = p.span`); a place a pass or the builder synthesises (a loop's break flag, a `?` temporary) keeps the no-source default. A backend that reports a diagnostic about a place (native's N0024, a captured variable passed `out`/`inout` from a closure) reads it there, at the argument's position, as the AST lowering did.
2. **`throw`.** The builder had no case for the `throw` statement (I0002 "the builder has no case for a throw"), though `TsThrow` existed and every pass already handled it (divergence checks, the verifier, the walker). `SThrow(x)` now builds as `TsThrow` of the built operand, so a function that throws builds on every backend that lowers from TIR.

## Tests

`tir_build_self_test.l`: an `inout` argument's place carries the argument's line and column (#9605); a function with a `throw` builds and verifies (#9606).
