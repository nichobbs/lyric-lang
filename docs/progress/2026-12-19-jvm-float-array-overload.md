# JVM: a slice[Float] resolves the host's float[] overloads (D1526, #10216)

The host overload resolver compared the JVM's `float[]` element (the class `java.lang.Float`) with `Float` by type equality, so a `slice[Float]` only ever fitted the `T[]` overload and crossed boxed (`Arrays.copyOf(xs, 5)` padded with `null`). It now resolves `float[]` and crosses as a bulk copy; the `Float` crossing is in the bytecode gate of `slice-byte-benchmark.sh`.
