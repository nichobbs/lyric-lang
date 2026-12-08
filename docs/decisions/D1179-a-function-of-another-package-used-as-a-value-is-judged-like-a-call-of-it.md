# D1179: a function of another package used as a value is judged like a call of it (docs/70 phase 6b follow-up)

**Status:** accepted; implemented. Extends D1185 and D1178. Needs no ruling on `Proven`.

## Context

The typed-IR call check (D1185) looked at the callee of each call node, so a function of another package that a `@proof_required` function only names as a value (passed, stored, returned) was not judged: the eventual call goes through the value, where the verifier cannot see it. The runtime side is not affected: a function value reaches the callee's public checked entry, which runs the precondition (docs/70 section 10.2). The mode check's name-based pass already refuses a function written by qualified name or selector, but not a callee the checker resolves from some other spelling.

## Decision

1. `crossCallsOf` also records a reference to a declaration of another package (an `XGlobal`) as a use as a value. The declaration lookup leaves out anything that is not a function (a `val` or `const` of the package), and the level rule is the call's: not `@axiom`, not `@pure` and not dominated by the caller's level is V0002.
2. The message says "through a function value" so the reader knows why a function that is never called is refused. The code is V0002, and the dedupe against the mode check's refusal (D1178) is by file, line and column as for a call.
3. Tests: `verifier_iface_self_test.l` (a function used as a value is refused, a `val` is not, an `@axiom` or `@pure` function is allowed) and `prove-imported-interface.sh` section 7 (both `lyric prove` and `lyric build`, and an `@axiom` function used as a value builds). The still-open question of recording `Proven` in the interface (docs/70 section 15) is unchanged.
