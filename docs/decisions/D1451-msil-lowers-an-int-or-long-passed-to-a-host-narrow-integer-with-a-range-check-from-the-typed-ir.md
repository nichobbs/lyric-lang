# D1451 - MSIL lowers an `Int` or `Long` passed to a host narrow integer with a range check from the typed IR (docs/70 phase 4c part 26)

**Status:** accepted; implemented (the `auto_ffi_self_test` refusals `SByte.IsNegative`, `Int16.IsNegative`, `UInt64.IsPow2` of the strict census, D1403). Extends #8482.

## Context

Part 25 could not find why `SByte.IsNegative(-1)` fell back while `Int32.IsNegative(-1)` lowered. The cause is two gaps, not one in `hostCallPlanMsil`:

1. The checker types the argument at the member's host parameter type, so the typed IR carries `CvBoxToHost` from `Int` to `extern System.SByte`; `lowerConvert` accepted only `Single` and `Double` as the target host value type.
2. The call's argument types then name `System.SByte`, a value type with no element byte, so `argCoercionInsns` (shared with the AST lowering) found neither an exact match nor the narrowing arm and declined.

## Decision

- `CvBoxToHost` from `Int` or `Long` to the host's `System.SByte`, `Int16`, `UInt16` or `UInt32` emits the checked narrowing (`conv.ovf.i1`, `.i2`, `.u2`, `.u4`) the AST lowering emits at the call, so a value outside the parameter's range throws `OverflowException`; to `System.UInt64`, an `Int` sign-extends and a `Long` is the bit pattern.
- `argCoercionInsns` accepts an argument that is already the narrow host value type of the parameter (`narrowPrimElemByte`) with no coercion.

## Verification

`scripts/ci/msil-via-tir/narrowhost.l`: identical output to the AST build, including the panic (exit 134) of an out-of-range `Int16` argument. `auto_ffi_self_test` 33 of 33 outside strict mode; under strict mode its narrow-integer refusals are gone.
