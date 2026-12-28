# Native builds stop running the AST monomorphiser (docs/70 phase 3c, #8613)

The native backend has lowered every function from the typed IR since D1073, with `Lyric.Tir.Mono` making the generic instances. It no longer also runs the AST monomorphiser (`Lyric.Mono`), as MSIL (D1383) and the JVM (D1438) already did not. `siblingGenericFuncs` and `pipeRenderingGenerics` are deleted. No backend now reads an AST specialisation; see D1590.
