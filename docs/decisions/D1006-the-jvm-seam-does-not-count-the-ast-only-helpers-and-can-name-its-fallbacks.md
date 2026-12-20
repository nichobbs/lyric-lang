# D1006 - The JVM seam does not count the AST-only helpers, and can name its fallbacks

**Status:** accepted, implemented in `Jvm.TirLower` (docs/70 phase 3c; the "no TIR body" group of 4b's JVM sweep, #8613; the native counterpart is D1002)

## Decision

The JVM sweep reported about 350 functions with "no TIR body". A function the checker or the contract elaborator appends to the AST after the TIR is built has no TIR body by design: the structural-`toString` renderers (`__lyric_str_N`, D282), the covariant conversions (`__lyric_cov_N`) and the range checkers (`__lyric_range_N`, #8031). The TIR carries the `toString` of the structured type, `CvCovariant` and `CvRangeCheck` as nodes, so these functions are dead once the lowering handles those nodes, and they go with the AST lowering. `tirTryFunction` no longer counts a missing body for a name with one of those prefixes. Every other function with no TIR body is still a counted fallback.

The census names its fallbacks on request: with `LYRIC_JVM_VIA_TIR_TRACE=1` each function kept on the AST path is listed with its reason (`    fallback fn <name>: <reason>`, `    bundled fallback fn <package>: ...`), as `LYRIC_NATIVE_TIR_TRACE=1` does on native. Without the variable the output is unchanged.

## Tests

`jvm-via-tir-e2e.sh` with `jvm-via-tir/astonly.l`: a program whose `toString` of a record and of a `List` need the checker's renderers builds both ways with the same output, the census has no "no TIR body" line (the one fallback is `main`'s structured `toString`, a lowering gap), and `LYRIC_JVM_VIA_TIR_TRACE=1` names that function.

## Consequences

What "no TIR body" still lists after this is a real gap in the builder or a pass, found by name with the trace.
