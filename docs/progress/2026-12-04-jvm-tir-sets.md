# JVM TIR lowers `Set` values (D1099)

docs/70 phase 4b part 7, #8613. `newSet` and the `Set.count`, `Set.contains`, `Set.add` and `Set.remove` builtins lower from TIR as `HashSet` calls, so the `Std.Set` instances at `Int` and `String` lower. Covered by `scripts/ci/jvm-via-tir/sets.l`.
