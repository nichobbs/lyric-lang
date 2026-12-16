# D1453 - MSIL lowers `Never` operands, `spawn` of a non-call, generic record patterns, `inout Self` fields and captured `inout` parameters from the typed IR (docs/70 phase 4c part 27)

**Status:** accepted; implemented. Extends D1403 (the strict census), D1432 (captured locals passed to an erased `inout Self`), D183 (an `out`/`inout` parameter refers to the caller's place).

## Context

The strict census over the compiler self-tests left five single shapes that the typed IR refused: `toString` of a `Never` and a `Never` tuple element (`"${Err(error = e)?}"`, `(Err(error = e)?, 1)`), `await` of a `spawn` whose operand is not a call, a record pattern of a generic record of the build, an `inout Self` argument that is a record field, and a lambda that captures an `out`/`inout` parameter.

## Decision

- **`Never`:** an operand that never exists ends the path (`ldnull; throw`, as `CvFromNever` does) and produces no text, no box and no tuple add.
- **`spawn` of a non-call:** the operand runs in place and its value is wrapped in a resolved task (the AST lowering's `wrapResolvedAsTaskMsil`); a call is still awaited by `lowerAwaitOperand` and a local of a `Task[T]` type is the handle.
- **Generic record pattern:** each field is read through the closed instance (`castclass` of the instance and `ldfld` through its TypeSpec, as `lowerGenericRecordField` does) and matched against the field's pattern at the substituted type.
- **`inout Self` field:** a record field passed to an erased `object&` parameter is its own address, reinterpreted with `Unsafe.As` (D183, the AST lowering's `emitByrefReinterpretMsil`), so the callee and the field alias: a write the callee makes to the field another way is not overwritten by a write-back. The `MemberRef` row is shared emission code (`unsafeAsByrefRowMsil`, `TirTokens.unsafeAsRow`) that survives the AST deletion.
- **Captured `out`/`inout` parameter:** the closure holds the value the place had when it was created (docs/01, D183); the checker rejects a write inside the lambda (T0087), so the copy cannot diverge. A parameter erased to `object&` or held in a cell still stays on the AST path.
- The two reason strings for an interface method whose signature has `Self` nested in a type argument are one string (`selfNestedReason`), used by the lowering and by `strictTolerated`.

## Verification

`scripts/ci/msil-via-tir/long_tail27.l` (8 of 8 from TIR, output identical to the AST build, including the aliasing of the field and a read of a captured `inout` after a later write). Under `LYRIC_MSIL_TIR_STRICT=1`, `inout_self_param`, `inout_aliasing`, `inbundle_generics`, `propagate_ctor_operand`, `nested_lambda_var_capture` and `closure_captured_var_byref` self-tests build and pass.
