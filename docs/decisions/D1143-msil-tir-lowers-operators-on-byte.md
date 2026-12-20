# D1143: Arithmetic and comparison operators on `Byte` are lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 2)

**Status:** accepted; implemented. Extends D976.

## Context

`Byte` values and `slice[Byte]` were lowered (D976) but an operator on two `Byte`s was a fallback ("an operator on Byte"). The AST lowering has two layers: `contract_elaborator/overflow.l` rewrites `+`, `-` and `*` of two `Byte`s in a checked unit into a computation that panics with `arithmetic overflow: Byte addition` (`subtraction`, `multiplication`) when the result leaves 0..255 (a sum or product above 255, a difference with `a < b`), and the code generator's own operators (`wrapByteArithMsil` and the unsigned arms of `BDiv` and `BMod`) wrap `+`, `-` and `*` modulo 256 with `conv.u1`, divide with `div.un` and take the remainder with `rem.un`.

## Decision

`lowerArith` handles `TPByte` with `lowerByteArith`: `/` and `%` are `div.un` and `rem.un`; `+`, `-` and `*` compute in an `int` and, in a checked unit (`TirLowerEnv.checkedArith`, the elaborator's own condition), panic with the elaborator's message when `r >>> 8 != 0`, otherwise (a wrapping package) `conv.u1`. Comparisons already work on the zero-extended 32-bit stack value.

## Verification

`scripts/ci/msil-via-tir/byteops.l` runs each operator and ends with a call that overflows; both builds print the same lines and panic with the same message, and every function lowers from TIR.
