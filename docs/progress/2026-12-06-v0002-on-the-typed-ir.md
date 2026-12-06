# 2026-12-06: V0002 is decided on the typed IR for calls through a value (docs/70 phase 6b, D1185)

Shipped: a `@proof_required` package that calls a dependency's function through a value (a method of a dependency's record, an interface method) is V0002 at `lyric build` and `lyric prove`, from the callee the checker resolved and the dependency's interface, not from a name. The pipeline's existing TIR gate supplies the built bodies; `Lyric.VerifierIface.crossPackageDiagnostics` does the check, and an unreadable dependency interface is warning W0043.

Tested by `scripts/ci/prove-imported-interface.sh` (a ninth case: a method through a value refused at prove and at build); `verifier_iface`, `modechecker`, `verifier`, `emitter_project`, `package_merge`, `iface_build` and `iface` self-tests unchanged.

Not yet: recording `Proven` in an interface (owner's decision pending), a function value that is not called.
