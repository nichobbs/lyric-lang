# D1455 - MSIL lowers a `ULong` array index and the zero of a host value type from the typed IR (docs/70 phase 4c part 27)

**Status:** accepted; implemented. Extends D1403 (the strict census).

## Context

Strict mode refused `a[i]` where `i` is a `ULong` (or a range subtype of one) in `fixed_array_panic_self_test`, and the zero value of a host value type (`TimeSpan.new()`, `default(T)` at a struct) in `import_extern_self_test` and `byref_extern_struct_dotnet_self_test`.

## Decision

- An array index of type `ULong` is checked as the `int64` it is stored in: a value of 2^63 or more is negative there, which the lower-bound check already refuses, and the out-of-range message boxes it as an unsigned value (`index 4294967297 out of range for array[3]`).
- The zero of a host value type is a local initialised in place (`ldloca; initobj; ldloc`), as `default(T)` is, instead of the array-zero path that refused it.

## Verification

`scripts/ci/msil-via-tir/ulong_index_zero.l` (2 of 2 from TIR, output, exit code and panic message identical to the AST build). Under `LYRIC_MSIL_TIR_STRICT=1`, `fixed_array_panic`, `import_extern` and `byref_extern_struct_dotnet` self-tests build and pass.
