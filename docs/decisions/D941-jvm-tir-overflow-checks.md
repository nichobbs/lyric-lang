# D941: integer overflow panics are lowered from TIR on the JVM (docs/70 phase 4b, slice 10)

Status: accepted; shipped. Slice 10 of the plan of D930; found by the sweep of the JVM self-tests (the TIR path wrapped where the AST path panics).

## Decision

D163 makes `+`, `-`, `*` and unary `-` on `Int`, `Long`, `UInt` and `ULong` panic on overflow in a user package (the standard library, and a file carrying the wrapping marker, wrap). The AST path rewrites each recorded site into the wrapping operation and a test before any backend sees it; TIR has the plain operator, so the lowering carries the policy: `TirUnitInput.checkedArith` is `not hasWrappingArith(userFile)`, as the native bridge computes it, and with it set every such operator spills its operands, computes the wrapping result and tests it:

- signed add: `(a ^ r) & (b ^ r) < 0`; signed subtract: `(a ^ b) & (a ^ r) < 0` (the AST rewrite's tests);
- `Int` multiply: the 64-bit product against the sign extension of the 32-bit one; `Long` multiply: `Math.multiplyHigh` against `r >> 63`;
- unsigned add: the wrapped sum below an operand (`compareUnsigned`); unsigned subtract: `a < b`; `UInt` multiply: the product of the zero-extended operands above `0xFFFFFFFF`; `ULong` multiply: `Math.unsignedMultiplyHigh` not zero;
- unary `-`: `MIN` panics.

A failure panics with `new RuntimeException("arithmetic overflow: <Type> <addition|subtraction|multiplication|negation>")`, the AST path's message. Division and remainder are not in D163's list and stay the plain instructions.

## Verification

`scripts/ci/jvm-via-tir/overflow.l` catches each overflow in a `try`, prints `overflow` or the value for the boundary cases, then overflows uncaught; `jvm-via-tir-e2e.sh` requires the same output on both builds and the same panic message.
