# 2026-12-16 - MSIL lowers a `return` of a `Never` value and an `Int`-literal module value at its `Long` type from the typed IR (docs/70 phase 4c part 27, D1454)

The derived `Hash` of a union (`return match ...` with every arm returning) and an annotated `Long` module value initialised by an integer literal lower from the typed IR; the latter also fixes a wrong result of the AST path. Fixtures `scripts/ci/msil-via-tir/never_return.l` and `module_val_long.l`.

Remaining on #8613: see the part 27 inventory.
