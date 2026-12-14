# MSIL: float patterns, `List.toList` and `List.remove` lower from the typed IR (docs/70 phase 4c part 22, D1412)

Range patterns on `Double` and `Float` (a NaN matches none), constant patterns on floats, `List.toList()` and `List.remove(x)` lower from the typed IR; five of the #10047 self-tests no longer report them under strict mode. The rest of #10047 (`Int.toInt`, `slice.slice`, `Byte` module values, `Unit` function locals) is open.
