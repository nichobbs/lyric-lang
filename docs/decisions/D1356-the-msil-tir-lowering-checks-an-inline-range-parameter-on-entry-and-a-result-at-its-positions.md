# D1356: the MSIL TIR lowering checks an inline range parameter on entry and a result at its positions (docs/70 phase 4c part 18)

**Status:** accepted; implemented. Extends D1254, D1285 and D1344; the JVM's counterpart is D1252.

## Problem

`refinedHazard` kept every function with an `in` parameter or a result of an inline range type (`Int range 0 ..= 100`, `Long`, `Double`) on the AST path: the AST lowering checks the parameter on entry and the result like an `ensures:` with asserts its contract elaborator inserts, which the typed IR does not carry. The value positions the builder does check (`CvRangeCheck`) had no subject for a result at the tail of a body.

## Decision

- The plain lowering checks each `in` range parameter on entry, in declaration order, with `RangeViolated: <function> parameter <name> must be in <range>` (`emitParamRangeGuards`, built on `emitRangeGuardOnSlot`, which `lowerRangeCheckAs` now shares).
- A result is checked where the builder wrote a `CvRangeCheck`: an explicit `return` already named `<function> result`; for the tail, `registerResultChecks` records that subject for the check nodes at the tail positions (through `if`, `match`, blocks and `unsafe`) under a key of the function and node, so an instance of a generic function does not share it.
- A range check on a call argument with no recorded subject is not emitted: the callee checks the parameter on entry, the only check the AST caller has, and the panic names the callee's parameter as before. A literal of the underlying type (integer or floating) in range needs no check and may be a result or `return` value.
- Still on the AST path: an `out` or `inout` parameter of a range type, a compound assignment to a place of a range type, and the async functions.

## Verification

`scripts/ci/msil-via-tir/refined_params.l` (every function but the AST's `__lyric_range_N` helpers from TIR; output, exit code and the panic text identical to the AST build for `Int`, `Long` and `Double` ranges at the tail, in `if` and `match` arms and a `return`) and `refined_param_bad.l` (2 of 2; the parameter violation names the function and parameter).
