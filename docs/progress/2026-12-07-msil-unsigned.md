# MSIL via-TIR: `UInt` and `ULong` lower from TIR (D1201)

docs/70 phase 4c, part 10, slice 7.

- D1201: unsigned types, literals past the sign bit, the unsigned orderings, `/` and `%`, the checked `+`, `-` and `*`, and `toString`/`println`/string concatenation rendered unsigned lower from TIR. Fixture `scripts/ci/msil-via-tir/unsigned.l` (9 of 9, identical on both lowerings, the last call carries). Still counted as fallbacks: unsigned `for` ranges and range patterns, the conversion and shift builtins (`UInt.toInt`, `ULong.toLong`, `shl`/`shr` on unsigned types), `Nat`.
