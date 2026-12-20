# D1038 - A `for` over an async generator iterates the direct call of an `isGenerator` function

**Status:** shipped

The checker types the call of an `async func` that yields as the type of the values it yields (`async func three(): Int`, `three()` is an `Int`; `SymbolTable.generatorCallSites` records it). The builder therefore already builds `for x in three()` as `TsFor(iter = XCall(Direct(three)))` with an `Int` iterable, and the MSIL lowering refused it ("a for loop over Int") because nothing in the TIR said the `Int` was a stream.

The TIR gains no node, type or conversion. What a `for` iterates is a generator exactly when its iterable is a `Direct` call of a function whose signature says `isGenerator`: `TSig.isGenerator` (the symbol entry a call checks against, set from the checker's signature, the TIR declaration and the monomorphiser's instances) and `IfDFunc.isGenerator` of the package interface (format version 8; the codec, the dump and the interface builder carry it, so a generator of a restored package is known too). The verifier checks it both ways (I0003): a `TsFor` whose iterable is a number, `Bool`, `Char` or `Unit` (not an iterable type) must be a `Direct` call of a generator (`for-iterable`), and a `Direct` call of a generator may stand only as the iterable of a `TsFor` (`generator-call`), so the `Int`-typed call cannot leak into expression position. A backend lowers a `TsFor` over such a call with the async-enumerator protocol.

A first-class `Stream[T]` type (a built-in like `Task[T]`, with a conversion wrapping the call) and a `TsForStream` statement were declined: generators are not first-class values, so no TIR expression of stream type exists apart from the iterable of a `for`. If generators ever become values (`val g = three()`, passing one to a function), `Stream[T]` is the path, and the verifier rules above are what to relax.

Pinned by `tir_build_self_test.l` (the shape, the symbol entry, the verifier), `tir_verify_self_test.l` (both rules), `iface_self_test.l` (the codec and dump) and `tir-builder-shapes-e2e.sh` (`generator_for`, and a generator of another package of the build).
