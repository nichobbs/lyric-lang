# JVM TIR lowers `for` over any host Iterable, the remaining compound updates and wire calls (D1132)

docs/70 phase 4b part 9, #8613. A `for` over a raw `ArrayList`, a `Path` or a host call's `Iterable`, `toString` of a host object, `xs[i] += v` on an `array[N, String]` and `box.value += v` on a generic record's scalar field lower from TIR on the JVM, and so does a call of a wire's generated factory. Covered by `scripts/ci/jvm-via-tir/hostiter.l` and `wires.l`.
