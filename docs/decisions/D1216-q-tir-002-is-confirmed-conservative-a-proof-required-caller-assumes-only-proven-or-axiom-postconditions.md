# D1216: Q-TIR-002 is confirmed conservative: a `@proof_required` caller assumes an imported postcondition only from a `Proven` or `@axiom` callee (docs/70 §10.3, §15)

Status: accepted. Owner ruling of 2026-12-08, recorded on issue #8613 (issuecomment-7502462199). Confirms D1181; resolves Q-TIR-002.

- Question (docs/70 §15, Q-TIR-002): may a `@proof_required` caller assume the postcondition of a `RuntimeChecked` callee? Doing so is sound for partial correctness, but docs/08 §10.4 forbids such calls.
- Ruling: no. The conservative policy that D1181 implements in `Lyric.VerifierIface.postconditionAssumed` is the rule: a `@proof_required` caller assumes an imported callee's `ensures:` only when the callee is `Proven` or `@axiom`. A caller that is not `@proof_required` assumes every postcondition, as D1181 already decides. Every precondition is a goal at the call whatever the callee's status.
- Consequence: a `@proof_required` caller can rely on a library function's postcondition only if the library was built with its proofs recorded in the interface (D1187), or the function is an audited `@axiom` (docs/17). There is no per-call opt-in.
- Q-TIR-002 moves from open to resolved in docs/70 §15. docs/06 only points at docs/70 §15 for the Q-TIR series, so it needs no per-question change.
