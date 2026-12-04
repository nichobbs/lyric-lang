# D1088: the JVM TIR lowering lowers the `Byte` and `UInt` widenings

Status: accepted (docs/70 phase 4b, part 7; #8613). Extends D1024.

## Decision

`CvWiden` of a `Byte` to `Int` or `UInt` is the identity: a `Byte` is held as its unsigned value in an `int` (docs/59), which already is the `Int` and the `UInt`. `CvWiden` of a `UInt` to `ULong` is `i2l` followed by a mask with `0xFFFFFFFF`, so a `UInt` of 4000000000 is the `ULong` 4000000000, not its sign extension. The other widenings keep falling back (`a widening from X to Y`); none is implicit in the language (`UInt` to `Long` is `T0060`).

The fixture `scripts/ci/jvm-via-tir/widen.l` runs through both paths in `jvm-via-tir-e2e.sh`.
