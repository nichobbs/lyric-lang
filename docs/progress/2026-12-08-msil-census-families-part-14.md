# MSIL typed-IR lowering: the part 14 census families (docs/70 phase 4c part 14, D1254, D1273, D1274)

`Int` range checks lower with the AST path's `RangeViolated` text (statement subjects plus the checker's recorded sites; in-range literals and operator operands need none), async calls inside async functions are awaited in place, host struct defaults, host base classes, delegates and slices through erased function values, undeclared host classes and `@NAME` patterns lower, and the standard library's generic records (`MapEntry`) are built and read through their TypeRef. The library census drops from 22 non-"no TIR body" fallbacks to the async impl method of lyric-search (`NativeSearchClient.indexBatch`).

Follow-up (D1275): `async` methods of `impl` blocks lower through the plain method path, so the library census has no fallback outside the AST monomorphiser's copies; the `asyncifaces`, `erased_funcs` and `range_check` fixtures pin it.

Follow-up (D1276): or-patterns that bind (alternatives share one slot per local), float literal patterns and `Unit` bindings lower from TIR; `or_binding.l` and `lambda_cross.l` are full-census fixtures, `patterns_misc.l` pins the three.

Follow-up (D1277): `==`/`!=` on generic unions and collections through erased slots; the compiler-closure census (`make selfhosted-compiler` with `LYRIC_MSIL_TIR_CENSUS_FILE`) has 13385 of 13741 functions on TIR before it, the remainder the AST monomorphiser's copies and about 20 functions (`Std.Sort` instances, functions used as values, a few erased tuple lists).

Follow-up (D1278): the collection rule of D1277 is argument-only; an erased `object` result typed as a collection is narrowed (the IL error `ilverify` found in `parseDtsFunctions`).
