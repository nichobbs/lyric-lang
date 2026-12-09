# D1265 - The JVM TIR lowering checks `UInt` and `ULong` ranges with unsigned comparisons

**Status:** shipped

Extends D1192 (an inline range parameter over `UInt` kept the AST path) and D1255.

`emitRangeGuard` compared with `lcmp` and the signed `if_icmp` family, so D1192 kept every inline range over `UInt` or `ULong`, as a parameter ("a parameter of the inline range type") and as a value ("a range check on UInt"), on the AST path. A `UInt` is an `int` and a `ULong` a `long` holding the unsigned bit pattern, so the bounds and the value are ordered with `Integer.compareUnsigned` and `Long.compareUnsigned` (a three-way result tested against zero, as the signed `lcmp` is). A `UInt` bound at or above 2^31 is pushed as its two's-complement `int` (`unsignedIntBits`), which a checked `toInt` would refuse.

The parameter entry check and `lowerRangeCheck` both take the unsigned flag from the underlying type. The panic message is unchanged.

`scripts/ci/jvm-via-tir/unsignedparam.l` is now a lowered fixture (3 of 3 from TIR) and stays below 2^31, because the AST path's own entry check is signed and wrong for a bound above it (#9786) and the fixture is run against that path's output. A bound of `3000000000 ..= 4000000000` was checked by hand: `3500000000u32` is accepted, `2999999999u32` raises `RangeViolated`. The strict-mode refusal test in `jvm-via-tir-e2e.sh` uses `unitcapture.l` (a captured `Unit` local) instead.
