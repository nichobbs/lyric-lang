# 2026-12-14: JVM TIR converts a primitive array at a generic record's array field (D1199, #9707)

docs/70 phase 4b, part 11, slice 6 (the #9707 remainder: the layout of value-generic types).

- `Jvm.TirLower.adaptTo` and `lowerField` convert a typed primitive array to and from the `ArrayList` of a generic record's `array[N, T]` field through the package's `__lyricArrToList_*` / `__lyricListToArr_*` helpers; `astTypeKey` keys a numeric type argument as `V<n>`.
- Fixture `scripts/ci/jvm-via-tir/valuegeneric.l`: 5 of 5 functions lowered from TIR (the repro of 3c part 11 gave 0 of 2 before: `first[3,Int]` unknown to the TIR path). The census groups this closes: "an array field of a generic record read at another layout" and the `#N[Int]` local, parameter and result groups for the shapes in the fixture; the after-count comes from this PR's CI.
