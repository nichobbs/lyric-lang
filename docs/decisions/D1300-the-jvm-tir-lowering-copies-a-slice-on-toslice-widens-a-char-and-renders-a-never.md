# D1300: the JVM TIR lowering lowers `toSlice` of a slice, a `Char` widening and `toString` of a `Never` (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D1260 and D1269 (small builtin families of the JVM lowering).

## Problem

The census of main's latest push run named three single-function fallbacks that are lowering gaps, not builder gaps: `a toSlice of slice[Int]` (`fixed_array_self_test.l`: `[1, 2, 3].toSlice()`, the bracket literal is typed as a slice), `a widening from Char to Int` (`auto_ffi_jvm_self_test.l`: a `Char` argument widened to a host `int` parameter) and `toString of Never` (`propagate_ctor_operand_self_test.l`: `"v=${Err(error = "interp")?}"`).

## Decision

- `toSlice` of a value of slice type is a fresh `Arrays.copyOf` of the `Object[]`, so the result is never aliased, as `append` and `concat` already have it (D991).
- `CvWiden` from `Char` to `Int`, `UInt`, `Long` or `ULong`: a `Char` is a JVM `char`, an unsigned 16-bit value that is an `int` on the stack, so the first two are no-ops and the others `i2l`.
- `toString` of a `Never` lowers the operand and pushes an empty string the path never reaches, so the stack shape of the surrounding expression is the string it expects.

## Verification

`scripts/ci/jvm-via-tir/tailmisc.l` (4 of 4 functions from TIR, 1 of 4 before) runs the three and prints what the AST path prints.
