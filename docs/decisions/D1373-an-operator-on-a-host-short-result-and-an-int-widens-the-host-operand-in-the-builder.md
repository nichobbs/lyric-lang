# An operator on a host `short` result and an `Int` widens the host operand in the TIR builder (docs/70 phase 5b part 4, D1373, #9969)

## Context

D1324 types a host method that answers a `short` as `extern java.lang.Short` (`System.Int16` on .NET). The checker accepts `Short.shortValue() + 1` and `Short.parseShort(s) < 100`, but the builder built the operator over an `extern java.lang.Short` and an `Int` and reported `an operator on operands of different types` (I0002): only a primitive operand was unified, and `convertValue` has no conversion from a host box class to a primitive.

## Decision

The builder states the widening on the host operand: in a binary operator, an operand of type `extern java.lang.Short` or `extern System.Int16` whose other operand is an `Int` is wrapped in `CvFromHost` to `Int`, so a backend never sees two types. The JVM lowering of that conversion is `shortValue()` (D1372). Only `Int` is targeted: the conversion the lowering emits is `Short` to `Int`, and a wider operand is unified from the `Int` by the existing primitive widening.

## Scope

JVM only for the fixture (`scripts/ci/jvm-via-tir/hostshortop.l`, `plusOne`, `small`, `scaled`). The .NET analogue `System.Int16.Parse(s) + 1` does not reach the builder: the checker gives `<error>` for the call itself on every path, with or without TIR, which is a checker gap in auto-FFI resolution of `Int16.Parse`, tracked on #9969.
