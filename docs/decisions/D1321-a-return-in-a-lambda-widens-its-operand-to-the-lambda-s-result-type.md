# D1321: a `return` in a lambda converts its operand to the lambda's result type (docs/70 phase 4b part 16)

**Status:** accepted; implemented. Extends D1285 and the `return` conversion of #9559.

## Problem

`returnedAsDeclared` converted the operand of a `return` to the enclosing function's declared result type, and left it as built inside a lambda. A lambda `{ n -> if n > 0 { return n }; return 0 }` of type `(Int) -> Long` therefore returned an `Int` where the lambda's result is `Long`; the JVM lowering refused the function (`a return value whose type is not the destination's`, `function_value_typing_self_test`) and kept it on the AST path.

## Decision

A `return` inside a lambda converts its operand to the innermost lambda's result type, with the same conversions a function's `return` takes (an upcast, a numeric widening, an in-range literal at the destination's type). Outside a lambda nothing changes.

## Verification

`scripts/ci/jvm-via-tir/lamreturn.l`: 3 of 3 functions from TIR, output identical to the AST path; `function_value_typing_self_test` lowers 17 of 17. A builder self-test checks the widening node in a lambda's `return`.
