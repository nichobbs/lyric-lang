# 2026-12-16 - MSIL substitutes type parameters inside a concrete `Map` field type (docs/70 phase 4c part 28, D1463)

A `Map[K, V]` field of a generic record, union case or protected type is closed over a use's type arguments, so constructing such a type lowers from the typed IR. Fixture `scripts/ci/msil-via-tir/generic_map_field.l`; `generic_protected_self_test` no longer refuses a function under `LYRIC_MSIL_TIR_STRICT=1`.

Remaining on #8613: host generic value types and `Map`/`Set` of tuples (part 29, D1465/D1466), emptying `strictTolerated`.
