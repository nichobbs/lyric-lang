# D1306: `.value` and `.error` of `Result` and `.value` of `Option` lower from TIR on the JVM (docs/70 phase 4b part 15)

**Status:** accepted; implemented. Extends D1260 (the `Std.Core` predicates) and the accessors of docs/08 section 6.2.

## Problem

The census (`result_ensures_accessor_self_test.l`: `ensures: result.isOk implies result.value >= 0`) names `builtin Result.value(Result[Int, DbError]): Int`, `builtin Result.error(...)` and `builtin Option.value(Option[Int]): Int`: the predicates lowered (D1260), the payload accessors did not.

## Decision

`lowerBuiltin` lowers the accessors as the AST lowering's `lowerBuiltinMonadAccessorJvm` does: the receiver is cast to the case class it must be (`Std/Core/Result$Ok`, `Result$Err`, `Option$Some`), the payload read from its erased `value` or `error` field and unerased to the node's type. A receiver of the other case is a `ClassCastException`, as on the AST path (the contract guards the access with `isOk`/`isErr`/`isSome`).

## Verification

`scripts/ci/jvm-via-tir/monadaccessors.l`: 5 of 5 functions from TIR (2 of 5 before); `result_ensures_accessor_self_test` loses its three fallbacks.
