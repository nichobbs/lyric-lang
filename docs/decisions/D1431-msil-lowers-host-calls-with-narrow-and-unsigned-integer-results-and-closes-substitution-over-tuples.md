# D1431 - MSIL lowers host calls with narrow and unsigned integer results, and substitutes through tuple signatures (docs/70 phase 4c part 24)

**Status:** accepted; implemented (#10047: "a host call whose result type ... is not VTSystem.SByte / VTSystem.UInt32").

## Decision

- A host call whose result is a `System.SByte`, `System.UInt16` (plan signature `int32`) or `System.UInt32` (plan signature `int64`, the plan's tail already holds the zero-extending `conv.u8`) is accepted as the TIR's host value type, and `CvFromHost` of a `System.UInt32` to a `Long` emits nothing (the value is already the `Long`). `isInt16ForInt` covers `System.Int16` the same way since D1390.
- `substTypeVars` substitutes the type parameters of a method of a generic type through a tuple's elements, so a call of a method returning `(Option[T], Int)` agrees with its closed result type.

## Verification

`scripts/ci/msil-via-tir/host_narrow_results.l` (1 of 1 from TIR; `SByte.MinValue`, `UInt16.MaxValue`, `UInt32.Parse`, `UInt32.MaxValue` at their widths and signs); `auto_ffi_self_test.l` loses the three "host call whose result type" fallbacks.
