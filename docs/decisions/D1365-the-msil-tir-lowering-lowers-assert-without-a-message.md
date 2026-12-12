# D1365: the MSIL TIR lowering lowers `assert` without a message (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1314 (the `assert` builtin with a condition and a message).

## Problem

The `assert` builtin was lowered only with two arguments, a condition and a `String` message; `assert(cond)` was refused ("an assert that is not given a condition and a message") and its function stayed on the AST path. It is the one family of #9923 that the corpus census (37 library builds, the examples) found in user packages besides the ones other work owns: `Ledger.Accounting.balancePreservation`, `Rbac.Policy.dominanceTransitive`, `ProveDemo.usingAssert`.

## Decision

`assert(cond)` is `if not cond { panic("assertion failed") }`, the text the AST lowering gives it. `assert(cond, msg)` is unchanged.

## Verification

`scripts/ci/msil-via-tir/assert_plain.l` (3 of 3 from TIR; the last call fails its assert and panics, exit 134).
