# 2026-12-24 - MSIL lowers generic async generator instances from the typed IR (docs/70 phase 4c part 26, D1452)

`each[T]`-style generators lowered at a record or union type now take their `MoveNext` from the typed instance, joined to the monomorphiser's AST copy as D1378 does for `async` generics. Fixture `scripts/ci/msil-via-tir/genericgen.l`.

Remaining of item 4: a generator whose parameter is a `Map` of tuples.
