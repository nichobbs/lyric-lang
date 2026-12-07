# 2026-12-07: aggregates built from an array-typed `T` own a copy, pinned on all targets (D1215, #9760)

docs/70 phase 3c part 11, slice 7. `arrayagg.l` (`Option`, tuple, record field, list at `array[2, Int]`, source mutated afterwards) runs on native, the JVM and MSIL, each printing the original values; no compiler change was needed, so #9760 closes with the fixture as evidence.
