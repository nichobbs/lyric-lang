# 2026-12-16 - MSIL lowers `List[Unit]` and `Map[_, Unit]` from the typed IR (docs/70 phase 4c part 27, D1456)

`List[Unit]` and `Map[_, Unit]` (construction, store, read) lower from the typed IR; `unit_value_self_test` is clean under strict mode. Fixtures `scripts/ci/msil-via-tir/list_unit.l` and `map_unit.l` (the latter strict only, the AST path emits an invalid program for it).
