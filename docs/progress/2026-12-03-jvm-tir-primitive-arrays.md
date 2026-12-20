# JVM TIR lowers primitive `array[N, T]` (D1081)

docs/70 phase 4b part 6, #8613. The JVM sweep with the switch on left about 40 functions on the AST path because of `array[N, Int]`; an array of a primitive element now lowers from TIR as the typed Java array (literal, element read and write, `length`, `for`, value copy, zero value), and so do `Byte` and `Nat` integer literals. Covered by `scripts/ci/jvm-via-tir/arrays.l`.
