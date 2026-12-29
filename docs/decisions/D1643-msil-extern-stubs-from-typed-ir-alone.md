# D1643: MSIL `@externTarget` stubs are built from the typed IR alone (#8894)

**Status:** accepted; implemented. Follows D1163 and D1442.

## Context

`@externTarget` stubs had two front halves: one read the `FunctionDecl`'s `TypeExpr`s, one the `TFnDecl`. The typed one was used when the two agreed exactly; where they agreed only up to `object` erasure (D1442) the AST types were emitted. The AST half also fed the delegate-slot resolution that the header builders use.

## Decision

- The AST front half is deleted. `externSigInfoOfFnMsil` builds the delegate-slot information from the `TFnDecl` for both the stub body and the headers; the two differ only in the type mapping they pass (the `TirLowerEnv` for bodies, `msilSigTy` for headers).
- A stub's declared parameter types are the types of its MethodDef header, not a second derivation from the typed declaration. This covers the generic struct (`ValueTask<T>`) a value crosses a signature boxed as (D1465).
- A stub the typed IR does not describe is a census fallback, which is `I0004`; there is no other stub to emit.
- Two erasure differences were fixed rather than reproduced. A reflection double-bracket alias (`Dictionary`2[[System.String],[System.String]]`) gave host arguments with empty names (`Lyric.Tir.Build.hostRefOfClrName`); and the alias lookup compared the CLR name text, so it now compares the head and the parsed arguments.
