# 2026-12-14: JVM TIR converts a primitive array at a generic record's array field (D1199, #9707)

docs/70 phase 4b, part 11, slice 6 (the #9707 remainder: the layout of value-generic types).

- `Jvm.TirLower.adaptTo` and `lowerField` convert a typed primitive array to and from the `ArrayList` of a generic record's `array[N, T]` field through the package's `__lyricArrToList_*` / `__lyricListToArr_*` helpers; an element write through such a field is `ArrayList.set` on the record's list, and a compound or by-reference element write stays on the AST path.
- Fixture `scripts/ci/jvm-via-tir/valuegeneric.l`: 5 of 5 functions lowered from TIR. `fixed_array_self_test.l` 33 of 33 on the JVM.
- **Withdrawn, with the reason:** naming a numeric type argument `V<n>` (so a TIR caller finds `first__V3__Int`). It made the TIR instance of a generic function over `array[N, T]` run, and that instance has no array copies (the checker records copy sites against the generic body's unresolved length), so it wrote its caller's array. Needs the builder/checker to record copies in generic array bodies; reported to the TIR builder session.
