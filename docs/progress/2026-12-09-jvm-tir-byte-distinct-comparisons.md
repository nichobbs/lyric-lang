# JVM on TIR: comparisons of a distinct type over `Byte` (docs/70 phase 4b part 14, D1270)

`==`, `!=` and the orderings of values of a distinct type over `Byte` compare the unwrapped, masked unsigned bytes (D1270). Arithmetic on such a type keeps the AST path.

Fixture: `scripts/ci/jvm-via-tir/bytedistinct.l` (4 of 4 from TIR). Census: `distinct_ops_self_test.l` 1 fallback before, 0 after (to be confirmed by the self-test run).
