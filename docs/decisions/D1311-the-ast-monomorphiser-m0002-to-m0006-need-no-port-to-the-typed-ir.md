# D1311 - the AST monomorphiser's M0002-M0006 need no port to the typed IR (docs/70 phase 4c part 19)

**Status:** accepted (extends D1309, D1310)

A package that stops running AST `Lyric.Mono` must not lose a diagnostic it raised. M0001 is ported (D1310); M0007 and M0009 belong to the typed-IR verifier work of 4b part 20 (D1387; M0009 was retired by D393). For the rest, the reachable case on the real pipeline was examined:

| Code | What it said | Why the typed IR needs no port, and the proof |
|---|---|---|
| M0002 | a call of a same-package generic the AST pass could not specialise | not reachable: nothing fixes the type argument, so the checker rejects the call first. Today that is `I0002` rather than the intended `T0224` (a checker gap, reported to the coordinator); the corpus case `unpinned_generic_result` (`T0224\|I0002`, both targets) pins that the program is rejected before AST mono. The typed IR has no unresolved type (`I0001`/`I0002` gate) and `Tir.Mono` raises `I0007` for an instantiation it cannot make. |
| M0004 | an imported generic whose type arguments cannot be inferred | the checker reports `T0224` first (`noteUnrecordedImportedCall` documents the AST site as an internal invariant); pinned by the existing corpus case `unpinned_type_argument`. |
| M0003 | the specialisation budget (10000) | the same condition as `Tir.Mono`'s `M0010` (polymorphic recursion). The code on the typed IR is `M0010`, a comparable limit (the key length) reached at once instead of after 10000 instances; its message now names the generic and the shape the instantiation grew into (`tir_mono_self_test.l`). A corpus case may accept `M0003\|M0010` only while both paths run; the switch PR that skips AST mono tightens it to `M0010`. |
| M0005, M0006 | a record `.copy` the AST pass could not desugar (a shared synthesised position; a receiver whose record type is unknown after specialisation) | limits of the AST desugaring; the typed IR has a native `.copy` typed by the checker. The fixture `scripts/ci/msil-via-tir/generic_copy.l` (a `.copy` in a generic function and in a generic record) prints the same on both lowerings. |

Also added: `scripts/ci/msil-via-tir/generic_unsigned.l`, a generic comparison and division at `UInt`/`ULong` past the sign bit, run both ways (extra coverage for what the AST pass re-checked, M0007's domain).

When AST mono is skipped (docs/70 phase 4c part 19, the switch PR), the emission sites of M0002-M0006 are unreachable for a skipping package because the pass does not run; the switch PR confirms that no path reaches them.

Follow-ups: the `I0002` alternative of `unpinned_generic_result` is temporary; the same-package `T0224` fix (4b part 5b4's PR, routed by the coordinator) tightens `expect` to `T0224` after this decision merges. The `M0003|M0010` tightening is done in the switch PR of docs/70 phase 4c part 19 (the PR that skips AST mono), tracked on #8613.

