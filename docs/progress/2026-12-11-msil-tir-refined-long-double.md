# MSIL on TIR: ranges over `Long`, `Double` and `Float` (docs/70 phase 4c part 17, D1344)

A local of type `Long range ...`, `Double range ...` or `Float range ...` and its range check lower from TIR (64-bit integer bounds; NaN-safe ordered comparisons for floating bounds), with the AST path's panic text. Pinned by `scripts/ci/msil-via-tir/refined_numeric.l`.
