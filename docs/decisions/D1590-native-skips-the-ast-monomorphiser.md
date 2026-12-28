# D1590: a native build no longer runs the AST monomorphiser (docs/70 phase 3c)

**Status:** accepted; implemented. Follows D1073 (native lowers only from the typed IR), D1383 (MSIL skips `Lyric.Mono`) and D1438 (the JVM does).

## Context

Since D1073 the native backend lowers every function from TIR, and `Lyric.Tir.Mono` makes the instances it lowers. The native bridge still ran `Lyric.Mono` on the AST ahead of that: it specialised value generics and the project's generics that could render a value (D606, D613, #9131), re-checked some of the specialisations, and the code generator never lowered a body from any of them. It was the last user of the AST monomorphiser.

## Decision

- `nativeMiddleEndOptions` sets `skipAstMono`, as the MSIL and JVM bridges do.
- The generic functions of each package stay in its AST file (`withGenericItems`, now also on the single-file path): the code generator declares them and the function-granularity reachability walk reads their bodies to find what they call.
- `siblingGenericFuncs` and `pipeRenderingGenerics`, which existed only to choose what to specialise from the AST, are deleted, with the recorded per-package imports that fed them (`originImportsByPkg`).

A `Char` bound to a type parameter still renders as a character: a TIR instance keeps the argument type (`Char` is not an `Int` in TIR), which is what the AST specialisation existed to recover.

## Not covered

The specialisation engine in `Lyric.Mono`, the re-check of specialisations in `pipeCheckAndMono` and the `__lyric_origin_imports` annotation are now unreachable from any backend. Deleting them is the next slice.
