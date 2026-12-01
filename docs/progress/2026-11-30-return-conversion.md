# A returned value is widened to the declared type like the tail (docs/70 phase 3c, D929)

## What shipped

- The builder converts the value of an explicit `return` to the function's declared numeric type with a node of its own (a `CvWiden`, or the literal at that type), as it already did for the tail expression (#9559). The JVM TIR lowering no longer counts such a function as a fallback.
- `tir_build_self_test.l` pins the widening of a returned `Int` and of a returned literal.
