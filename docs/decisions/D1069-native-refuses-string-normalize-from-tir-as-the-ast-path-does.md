# D1069: native refuses String.normalize and isNormalized from TIR as the AST path does

Status: accepted (docs/70 phase 4a, #8613; follows D1067; the gap itself is #7304 / #7452).

## Context

`--target native` has no Unicode normalisation tables (`lyric-rt` has none), so `s.normalize()` and `s.isNormalized()` are refused. The AST path refuses them two ways: inside `Std.String` (the wrappers' own bodies, which reachability marks for any `x.normalize()` by its bare name) it emits a runtime panic, so a program that never calls the String method still builds; anywhere else it fails the build at compile time naming the method (`native_string_normalize_panic_self_test.l` pins both). The TIR lowering reported the two builtins as unsupported, so the functions holding them stayed on the AST path and counted as fallbacks.

## Decision

The TIR lowering produces exactly what the AST path produces: in a function of `Std.String` a runtime panic with the same text and an undefined result of the method's type; elsewhere a hard failure with the same message. The gap stays a documented one; it stops being a census fallback and the AST path's copy of the refusal goes with the AST path.

## Consequences

`native_string_normalize_panic_self_test.l` passes unchanged.
