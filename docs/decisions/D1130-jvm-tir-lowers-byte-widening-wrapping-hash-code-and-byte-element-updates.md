# D1130: the JVM TIR lowering lowers `Byte` widening and wrapping, `hashCode`, `Float.toChar`, `Byte` element updates and `for` over more host collections and config block reads

Status: accepted (docs/70 phase 4b).

More of the builtins and conversions the census listed as fallbacks, lowered as the AST lowering has them:

- A `Byte` widened to `Long` or `ULong` is masked to its unsigned value and sign-extended (`Byte` to `Int` and `UInt` were D1100).
- `Byte.wrappingAdd`, `wrappingSub` and `wrappingMul` wrap modulo 256 whatever the build profile (D163): the plain `int` operator on the unsigned operands, masked to the low eight bits.
- `hashCode(x)`, which `@derive(Hash)` writes for every field, boxes the value and dispatches `Object.hashCode()` virtually, so a record's own override runs.
- `Float.toChar` is range checked as the `Double` the `Float` widens to exactly, with the helper of `Double.toChar` (D1056).
- `xs[i] op= v` on a `Byte` element of an `array[N, T]` or a `List` (the element read is masked to its unsigned value, the result stored back as the low eight bits and checked for overflow like the plain operator).
- `for x in c` over a host `java.util.List` and the key view of a `ConcurrentHashMap` (`KeySetView`) uses the host collection's `Iterator`, as `Set` and the map views already did (D1101).

- A read of a field of a `config { }` block of the unit's package (`Settings.port`, key `Pkg::Block::field`) is a `getstatic` of the block's class (`configField` lookup of the code generator, #3228) instead of a global that is not a `val` of the unit.

Covered by `scripts/ci/jvm-via-tir/hostmisc.l`; the config block read by `config_block_self_test.l` under the TIR switch.
