# D939: contract clauses are lowered from TIR on the JVM (docs/70 phase 4b, slice 8)

Status: accepted; shipped. Slice 8 of the plan of D930.

## Decision

The bridge runs `Lyric.Tir.Contracts` (D502) on the unit's TIR after `?`, the unsigned conversions and the loop invariants, with the manifest's `[contracts]` switch (`contractsEnabled`) and no other package visible: the package's own `requires:` and `ensures:` clauses become `assert(cond, message)` calls in the function bodies, the postconditions at every way out. The unit is marked `contractsElaborated`, and only then does `Jvm.TirLower` accept a function that has clauses (a function with a `when:` barrier stays on the AST path). The builtin `assert(cond, message)` is lowered as the AST lowering has it: the condition, `ifne` past the failure, the message, and `new RuntimeException(message)` thrown, so a violated clause panics with the AST path's text. A body that calls a construction checker (`__lyric_checked_T`, D505) is a fallback by its callee (the AST lowering names its own checkers), so a type with an invariant is never silently unchecked.

Caller-blame cross-package checks are docs/70 phase 6 and not part of this slice.

## Verification

`scripts/ci/jvm-via-tir/contracts.l` is built both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR; the same program, which ends in a violated precondition, must panic with the same message on both.
