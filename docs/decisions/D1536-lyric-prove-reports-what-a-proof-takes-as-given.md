# D1536 - `lyric prove` reports the axiom calls and assume statements a proof takes as given

**Status:** shipped

A `discharged` goal in `lyric prove --json` gave no sign that it rested on an `@axiom` function whose body is never proved, or on an `assume` in an `unsafe` block. A reader of the output could not tell a proof from a proof modulo three axioms, and a CI gate could not fail a change that started relying on a new one. The comparison with a verified-to-machine-code language (docs/07, Rattle) made the gap concrete: its documentation states the trusted base and what a result assumes; Lyric's did not.

## Decision

1. **A statement of what a proof trusts**, `docs/15-phase-4-proof-plan.md` section 18 (with the book's section 18.9): the components a result depends on (solver, VC generator, front end, the weaver, the backends, which are not part of the proof), the assumptions a proof can carry (`@axiom` functions, imported postconditions, `assume` statements, the numeric model, `--allow-unverified`), and what it does not cover (termination, timing, resource exhaustion, the environment, interleavings, packages built without proofs).
2. **The mode checker records the first two kinds of assumption it already walks past.** `Lyric.ModeChecker.checkFile*` returns `axiomCalls` (one `AxiomCall {caller, callee, span}` per pair of a `@proof_required` function and an `@axiom` function it calls, same-file, per-function imported or per-package imported) and `assumes` (one `AssumeUse {function, span}` per `assume` inside `unsafe`; an `assume` outside `unsafe` stays `V0009` and is not recorded). `Lyric.Verifier.ProofSummary` carries both.
3. **`lyric prove --json` gains a top-level `assumptions` object** (`axiomCalls`, `assumes`, `allowUnverified`), docs/15 Appendix A.7, as a new field under A.6's rule (existing keys are unchanged). Without `--json`, a proof-required run that has either list non-empty prints one line counting them.

## Why the mode checker

It resolves every call's callee level already (V0002), for functions of the file, per-function imports and per-package imports, so the axiom test is the level it computed. Recording at the call in the VC generator (`translateResolvedCall`) would report exactly the contracts the proof used, but `VEnv` is built at thirteen sites, each of which would have to carry the log, and a missed one would drop entries from a report whose purpose is to be complete.

## What is not reported yet

An imported callee whose postcondition is assumed because it is Proven (docs/15 section 18.3 item 2), an axiom reached only through a contract clause, and the numeric model. Section 18.3 and Appendix A.7 say so. Recording these needs the VC generator's call translation and is the follow-up.

## Verification

`modechecker_self_test.l` covers a call to a same-file axiom (once per caller and callee), a proof-required callee (not recorded), a runtime-checked package (nothing recorded), a per-function imported axiom (named with its package), an `assume` inside `unsafe` and one outside it. `lyric prove --json` on a file whose only goal rests on an `@axiom` function lists it.
