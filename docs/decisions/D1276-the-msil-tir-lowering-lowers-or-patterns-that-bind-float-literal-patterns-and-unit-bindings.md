# D1276 - the MSIL TIR lowering lowers or-patterns that bind, float literal patterns and `Unit` bindings

**Status:** accepted; implemented (docs/70 phase 4c part 14). Extends D1273.

## Decision

- **Or-patterns that bind.** The alternatives of an or-pattern bind the same locals (the typed IR's rule): the first alternative declares each local's slot and a later alternative stores into the slot already declared for the local id, so the arm body reads one slot whichever alternative matched. `or_binding.l` and `lambda_cross.l` lower fully; they no longer pin the fallback.
- **Float literal patterns.** A `Float` or `Double` literal pattern compares with `ldc.r4`/`ldc.r8` and `bne.un`, as the AST lowering's comparison does.
- **`Unit` bindings.** `val u = unitCall()` runs the initializer for its effects and records no slot (`slotTys` marks the local `void`); a read of the name emits nothing.

## Verification

`msil-via-tir-e2e.sh`: the new `patterns_misc.l` (an or-pattern over union cases binding `n`, float literal patterns, a `Unit` binding), the updated `or_binding.l`, `lambda_cross.l` and `lambda_instances.l`.
