# 2026-12-24 - MSIL lowers generics at Unit, Unit fields and function values over Unit from the typed IR (docs/70 phase 4c part 26, D1450)

Instances at `Unit`, `Unit` fields of records and generic records, `func(Unit): Unit` values, lambdas with a `Unit` parameter and captured `Unit` locals lower from the typed IR; `toString` of a `Unit` expression runs its operand. Fixture `scripts/ci/msil-via-tir/unitgeneric.l`.

Remaining: `List[Unit]` and `Map[_, Unit]` (`unit_value_self_test`, three refusals), tracked on #8613.
