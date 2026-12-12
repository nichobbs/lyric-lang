# TIR builder: an operator on a host `short` result and an `Int` (docs/70 phase 5b part 4, D1373, #9969)

`Short.shortValue() + 1`, `Short.parseShort(s) < 100` and `3 * Short.parseShort(s)` build from TIR: the host box operand is widened to `Int` with `CvFromHost` in the binary-operator build (`widenHostBoxOperand`, `tir/build/build_expr.l`), where it was an I0002 "operator on operands of different types". Pinned by `scripts/ci/jvm-via-tir/hostshortop.l` in `jvm-via-tir-e2e.sh`. The .NET `System.Int16.Parse` form is a checker gap, noted on #9969.
