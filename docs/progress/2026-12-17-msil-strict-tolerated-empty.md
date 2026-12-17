# MSIL: strict mode tolerates no fallback (D1489)

`strictTolerated` is deleted. A single-file strict build skips the AST monomorphiser like a project build, the `__lyric_range_<n>` helpers are dropped with the AST bodies, and the members of per-length protected classes (`Ring__V3`, `Slots__V2`) lower from the typed IR with the length bound to the class's value. The `check_fallbacks` fixtures of `msil-via-tir-e2e.sh` are all-lowered `check_fixture`s.
