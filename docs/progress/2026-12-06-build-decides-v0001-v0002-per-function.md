# 2026-12-06: `lyric build` decides V0001 and V0002 per function from the interfaces it holds (docs/70 phase 6b, D1184)

Shipped: the build pipeline's mode check reads the per-function level table of every imported package a build holds an interface of (a restored dependency's, or a package built earlier in the same build), so a `@proof_required` package that calls a `@runtime_checked` dependency's function is V0002 at `lyric build`, as it already was at `lyric prove`. A qualified call that arrives as a multi-segment path is checked too.

Tested by `scripts/ci/prove-imported-interface.sh` (a build refused with V0002, a build that calls an `@axiom` function accepted); `verifier_iface`, `modechecker`, `verifier`, `emitter_project`, `package_merge`, `iface_build` and `iface` self-tests and the prove scripts unchanged.

Not yet: calls through a value (`x.f()`), recording `Proven` in an interface.
