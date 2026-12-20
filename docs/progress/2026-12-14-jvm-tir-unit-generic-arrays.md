# 2026-12-14: JVM via-TIR lowers Unit parameters, generic interface methods and arrays in generic records (D1193)

docs/70 phase 4b, part 10, slice 3.

- A `Unit` parameter and a `Unit` argument lower (an `Object` holding `null`, D271); a generic method called through an interface lowers; a typed primitive array read from a generic record's field lowers (#9760, lowering half).
- Fixture `scripts/ci/jvm-via-tir/unitgeneric.l`.
