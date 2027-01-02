# Native: ULong range and distinct types

`--target native` lowers `toLong()` on a distinct or range type over `ULong` (it was N0007) and prints `ULong` range
bounds unsigned in `tryFrom`/`from` range messages. `unsigned_literal_max_self_test.l` now runs in the native CI lane
(#10720).
