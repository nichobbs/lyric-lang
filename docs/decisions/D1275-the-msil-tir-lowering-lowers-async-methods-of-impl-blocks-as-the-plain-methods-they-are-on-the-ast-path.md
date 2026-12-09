# D1275 - the MSIL TIR lowering lowers `async` methods of `impl` blocks as the plain methods they are on the AST path

**Status:** accepted; implemented (docs/70 phase 4c part 14). Extends D1273.

## Decision

The AST lowering emits an `async` method of a record or an `impl` block as an ordinary method with the declared result type, its awaits blocking (only top-level `async func`s are state machines). `lowerTirFunctionAs` therefore accepts `fn.isAsync` for a method (`isMethod`), lowering `await` through the blocking path it has for plain functions, and still requires the result type to be the AST lowering's, so a method the AST path emits differently stays a counted fallback. lyric-search's `NativeSearchClient.indexBatch` (the last non-"no TIR body" fallback of the library census) and the `async` methods of `asyncifaces.l` lower from TIR.

## Verification

`msil-via-tir-e2e.sh`: `asyncifaces.l` is a full-census fixture (4 of 4); the new `erased_funcs.l` names the fixture for D1273's erased function values (a `List` of functions, an `Option` of one, a function over functions, a slice a function value returns); `range_check.l` gains a comparison against an out-of-range literal.
