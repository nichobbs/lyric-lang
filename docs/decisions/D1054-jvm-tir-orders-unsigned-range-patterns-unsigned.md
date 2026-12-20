# D1054: the JVM TIR lowering orders a range pattern on `UInt` and `ULong` unsigned

Status: accepted (docs/70 phase 4b, part 6; #8613).

## Decision

A range pattern whose scrutinee is a `UInt` or a `ULong` compares each bound with `Integer.compareUnsigned` or `Long.compareUnsigned`, so a value at or above 2^31 or 2^63 (negative as a signed `int` or `long`) lies in a range written with such bounds, as `docs/01` specifies (`case 3000000000 ..= 4000000000`, #7842). The signed comparison stays for every other integer. The identity conversions `UInt.toUInt` and `ULong.toULong`, which the middle end writes on an unsigned operand, lower to nothing.

The fixture `scripts/ci/jvm-via-tir/unsignedrange.l` runs through both paths in `jvm-via-tir-e2e.sh`; `collfallbacks.l` no longer expects a fallback for the range.
