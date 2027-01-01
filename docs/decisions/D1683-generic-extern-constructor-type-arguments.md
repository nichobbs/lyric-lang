# D1683 - A generic extern's `.new()` takes its type arguments from its result (#10588)

**Status:** shipped.

## Context

`Tup.new(1, 2)` on `extern type Tup[A, B] = "System.Tuple`2"` ended in an
internal compiler error: the receiver names the open type, so the builder had no
types for the constructor's `T1`, `T2` parameters.

## Decision

The arguments are those of the type the result is used at (an annotation, a
parameter, a return type).  A call that gives nothing to take them from, and one
that writes them in the expression (`Tup[Int, Int].new(..)`), is **T0272**.
A class the
build cannot find is reported first, as **T0245**.  Inferring them from the arguments is left to Q48-001.
