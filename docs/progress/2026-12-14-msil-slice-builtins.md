# MSIL typed-IR lowering: `toSlice` of a bracket literal and `slice` of a list-backed slice (docs/70 phase 4c part 23, D1423)

`[1, 2, 3].toSlice()` is the literal itself, and `slice(start, end)` of a slice of classes or functions copies the range into a fresh list after the bounds check, with the array slices' panic message; `concat` of such slices and `==`/`!=` of slices (by reference) lower too. Tracked in #10045 and #10047.
