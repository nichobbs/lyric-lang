# JVM TIR lowers `String` searches, code units and Unicode forms (D1050)

docs/70 phase 4b part 6, #8613. `indexOf` and `lastIndexOf` (the raw `Int` form), `codeUnitAt`, `normalize` and `isNormalized` lower from TIR on the JVM, which removes five of the most frequent fallback reasons of the bundled standard library (about 1500 functions). Covered by `scripts/ci/jvm-via-tir/strsearch.l`.
