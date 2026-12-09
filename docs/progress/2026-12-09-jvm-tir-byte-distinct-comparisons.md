# JVM on TIR: comparisons of a distinct type over `Byte` (docs/70 phase 4b part 14, D1270)

`==` and `!=` of values of a distinct type over `Byte` compare the unwrapped, masked unsigned bytes (D1270). Arithmetic on such a type keeps the AST path.

Fixture: `scripts/ci/jvm-via-tir/bytedistinct.l` (3 of 3 from TIR). Census: `distinct_ops_self_test.l` 1 fallback before, 0 after (19 of 19 functions from TIR; its 9 tests pass on the JVM).
