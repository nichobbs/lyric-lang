# 2026-12-16 - MSIL lowers a `ULong` array index and the zero of a host value type from the typed IR (docs/70 phase 4c part 27, D1455)

A `ULong` (or `ULong` range subtype) index of a fixed-size array and `T.new()` / the zero of a host value type lower from the typed IR. Fixture `scripts/ci/msil-via-tir/ulong_index_zero.l`.
