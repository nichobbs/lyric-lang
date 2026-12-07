# D1159: a JVM `impl` member of an interface declared in its own file lowers from TIR with the clauses it inherits (docs/70 phase 3c part 11)

**Status:** accepted; implemented. Completes the same-file half of #9737 (D1170 did the cross-package half). Extends D1032.

## Context

D1032 made the TIR builder build the `requires:`/`ensures:` clauses an `impl` member inherits from an interface of the same file, and D1170 did the same from another package's interface. The JVM TIR lowering still kept every member whose interface of the file has a clause on the AST path (`inheritsContracts`, the fallback `an impl method of an interface method with contracts`: 73 functions in the corpus census of 2026-12-07), so those functions blocked the JVM strict mode.

## Decision

The JVM no longer decides from the AST. `tirTryMethod` loses `inheritsContracts`; a member lowers from TIR whenever the builder knows its inherited clauses (`TFnDecl.inheritsKnown`, false for a generic interface, a colliding parameter name or a clause the builder could not read), and `ifaceMayHaveContracts` is deleted.

## Verification

`scripts/ci/jvm-via-tir/ifacecontracts.l` through `jvm-via-tir-e2e.sh`: every function lowers from TIR, outputs equal the AST path's, and a violated inherited `ensures:` panics with the same message. `collfallbacks.l` no longer lists the case as a fallback.
