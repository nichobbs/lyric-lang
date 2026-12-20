# D1270 - The JVM TIR lowering compares the values of a distinct type over `Byte`

**Status:** shipped

Extends D1252 (operators on a distinct type) and D1255.

`Tag.from(200u8) == Tag.from(200u8)` with `type Tag = Byte` fell back with "an operator on Tag": `distinctOperand` knows the signed kinds (`Int`, `Long`, `Float`, `Double`), not `Byte`, whose operators mask.

`==` and `!=` of two values of one distinct type over `Byte` unwrap each through the wrapper's `$value()`, mask it to the unsigned value (the accessor may leave the signed JVM `byte`, D1024) and compare the two as `int`s, so `200` is not `7` and equals itself (the checker allows only `==` and `!=` on a distinct type, T0033). Arithmetic on a `Byte`-backed distinct type keeps the AST path: its derived result is wrapped again through `from`, which would need the byte-width wrap of `lowerByteArith` as well.

`scripts/ci/jvm-via-tir/bytedistinct.l` (3 of 3 from TIR; 1 of 3 before) is run against the AST path's output. `distinct_ops_self_test.l` loses its fallback.
