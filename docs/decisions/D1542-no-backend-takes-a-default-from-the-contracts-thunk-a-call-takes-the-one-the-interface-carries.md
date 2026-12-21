# D1542: no backend takes a default from the contract metadata's thunk; a call takes the default the interface carries (docs/70 phase 5b)

**Status:** accepted; the audit D1173 asked for. Lifts D1173's wait.

## Context

D1173 held the checker's switch to interface-built dependency items until the MSIL and JVM AST lowerings were deleted, because those lowerings filled an omitted defaulted argument from the declaring package's compiled thunk (`__lyric_default__...`, the `= Pkg.<thunk>()` parameter form of the contract metadata's source) while the interface carries a default only as typed IR (D482). The AST lowerings are gone: D1125 deleted the JVM body lowering and D1527 the MSIL one.

## Audit

- `Lyric.Tir.Build.buildForeignDefaultArg` is the only place a defaulted argument of a restored package is supplied. A parameter whose default is a thunk call (`isDefaultThunkCall`) is built as a call of the compiled thunk (`buildThunkDefault`); any other default is read from the interface with `readCarriedDefault`, the carried expression placed at the call and converted to the parameter's type.
- No code generator reads a default: the MSIL registries that held one (`funcDefaultExprs`, `ctorDefaultExprs`, `defaultDeclPkg`) were deleted with D1529, and the JVM and native lowerings take every call from the typed IR the builder produced, defaults placed.
- A parameter or field that has a default and whose interface entry has none (`defaultCarriable` rejects its shape, or it is a field of a generic record, D482) is the only case that still needs the thunk.

## Decision

1. The thunk stays, for the one case above. `synthesizeDefaultThunks` still runs and the contract metadata still records the thunk call, so a package whose interface does not carry every default is read from its contract metadata (D1541), where the parameter's default is the thunk call.
2. A package whose interface carries every default it declares is read from the interface: its parameters have a placeholder default (`= 0`, `IfaceItems`) that the checker reads as "this argument may be omitted", and the builder takes the real one from the interface.
3. Deleting the thunks (and `synthesizeDefaultThunks`) needs every default carried, or a way to carry the rest: tracked in phase 5c with the deletion of the contract metadata.
