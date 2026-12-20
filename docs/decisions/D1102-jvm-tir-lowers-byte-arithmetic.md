# D1102: the JVM TIR lowering lowers `Byte` arithmetic, comparisons and `toString`

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D1100.

## Decision

A `Byte` is held as its unsigned value (0..255) in an `int`, but a read of a field or element can leave it as the signed JVM `byte`, so every operand is masked with `0xFF` (a no-op when already masked) before it is used. The comparisons then are `int` comparisons of the unsigned values. `+`, `-` and `*` are computed in an `int`: in a checked build (the default) a result outside 0..255 panics with `arithmetic overflow: Byte addition` (`subtraction`, `multiplication`), the AST path's message (D163; `200u8 + 100u8` panics), and in an unchecked build it is reduced modulo 256 by the mask; `/` and `%` of unsigned values stay in range. A compound assignment (`x += y`) to a local or a field is the same operation on the masked current value, and `toString` prints the masked value. A compound assignment to a `Byte` array element and an `out`/`inout` `Byte` stay on the AST path.

The fixture `scripts/ci/jvm-via-tir/bytes.l` runs through both paths in `jvm-via-tir-e2e.sh`.
