# TIR: `for` over an async generator (docs/70 phase 3c, D1038)

`TSig.isGenerator` and `IfDFunc.isGenerator` (interface format 8) say a callee is an `async func` that yields; the verifier accepts a call of one only as the iterable of a `TsFor`, and requires a `TsFor` over a number, `Bool`, `Char` or `Unit` to be one. The builder's output for `for x in gen()` is unchanged (the direct call as the iterable); backends (MSIL 4c part 6, JVM 4b) key on the callee's `isGenerator` to lower it.
