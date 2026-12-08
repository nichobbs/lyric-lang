# D1188: a consumer trusts `Proven` only at its own verifier version (docs/70 §10.3)

Status: accepted (docs/70 phase 6b part 2, slice 1). Owner ruling of 2026-12-08 on #8613. Extends D1181 and D1187.

- `Lyric.VerifierIface.trustedProof` reads an `IfPProven(v, h)` as `IfPNone` unless `v` equals the reading compiler's `verifierVersion`. `postconditionAssumed` and `calleeTrustOfDecl` take the trusted reading, so a stale `Proven` (a library proved by an older or newer verifier) gives a `@proof_required` caller nothing to assume, as an unproven callee gives it nothing, and the caller's proof fails instead of resting on a proof the reading verifier did not make. A caller that is not `@proof_required` still assumes every postcondition, as D1181 decides.
- `Lyric.VerifierIface.proofIsStale` names the case so `lyric prove --explain` and diagnostics can say "proved by `<old>`, this verifier is `<new>`" rather than "unproven".
- A function of a package at a different version is also not Proven for the purposes of `resolveProven`: an imported callee's hash counts only when its proof is trusted.
- No migration step: rebuilding the library with `--prove` records the current version.

Covered by `verifier_iface_self_test.l`.
