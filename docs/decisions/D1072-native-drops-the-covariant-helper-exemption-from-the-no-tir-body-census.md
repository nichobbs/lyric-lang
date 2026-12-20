# D1072: native drops the covariant helper exemption from the "no TIR body" census

Status: accepted (docs/70 phase 4a, #8613; follows D1037).

## Context

The checker's covariant conversion helpers (`__lyric_cov_N`) were appended to the AST after the TIR was built, so the TIR had no body for them and the native bridge exempted them from the "no TIR body" census (they were dead once the TIR lowering handled `CvCovariant`). D1037 builds the TIR with covariant sites passed through the helpers as typed functions on dotnet and native, so `CvCovariant` no longer reaches the native lowering and the helpers have TIR bodies.

## Decision

The `__lyric_cov_` prefix leaves the exemption in `tirTry`; a helper with no TIR body now counts as a fallback like any other function. The `__lyric_str_` exemption stays until the structural `toString` of instantiated generics is built in `Tir.Mono` (D1093) and goes with the AST path.

## Consequences

`covariant_conversion_self_test.l` has no fallback on native.
