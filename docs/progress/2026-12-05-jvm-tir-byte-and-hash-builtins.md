# JVM TIR lowers `Byte` widening and wrapping, `hashCode`, `Byte` element updates and config block reads (D1130)

docs/70 phase 4b part 9, #8613. A `Byte` widened to `Long` or `ULong`, `Byte.wrappingAdd`/`wrappingSub`/`wrappingMul`, `hashCode(x)`, `Float.toChar`, `xs[i] op= v` on `Byte` elements and `for` over a host `java.util.List` or `KeySetView` lower from TIR on the JVM. Covered by `scripts/ci/jvm-via-tir/hostmisc.l`.
