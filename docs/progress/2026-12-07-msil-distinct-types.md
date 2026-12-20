# MSIL via-TIR: distinct and range subtypes lower from TIR (D1200)

docs/70 phase 4c, part 10, slice 6.

- D1200: `T.from(x)` (`CvWrapDistinct`), the unwrap (`CvUnwrapDistinct`) and `T.tryFrom(x)` (`IoTryFrom`) lower from TIR through the synthesised factories and `value` field of the type's class (`TirLowerEnv.distinct`). Fixture `scripts/ci/msil-via-tir/distinct.l` (6 of 6, identical on both lowerings, the last call violates the range). `RangeSubtypeSelfTest`: 31 of 65 functions lowered, 39 of 39 tests on both; the largest remaining group there is `UInt`/`ULong` (locals, parameters, literals, `tryFrom` of an unsigned range), then `toString`/`println` of a distinct value and ranges over `Long`/`Double`.
