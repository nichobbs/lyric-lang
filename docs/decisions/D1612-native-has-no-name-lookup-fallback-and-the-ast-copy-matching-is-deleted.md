# D1612: native binds calls only through the typed IR; the AST-copy matching is deleted (docs/70 phase 4, #8896)

**Status:** accepted; implemented. Follows D1073 and D1590.

## Context

#8896 listed three name lookups native kept: calls in bundled standard-library units (compiled unchecked, so without checker sites), specialisations renamed by `Lyric.Mono`, and calls a pass synthesised. Since D1073 every function is lowered from the typed IR, where each call carries its callee's `SymbolId`, so the `bareSig` and `sitedSig` lookups were already gone. Since D1590 native runs no AST monomorphiser, so no AST copy exists to name an instance after.

What was left only fed those lookups or matched copies that cannot exist: `registerTirInstancePass` and `tirAstInstName` (naming an instance after a `Lyric.Mono` copy, which could also capture a user function whose name looked like one, such as `heading__Msg`), `LlvmTir.tirAstTypeKey`, the `__priv_<Pkg>_<name>__copy` lookups and `Ctx` / `CodegenUnit` fields written and never read (`sigAlts`, `calleeSites`, `methodCallArities`, `curOrigin`).

## Decision

Delete them. `registerTirInstanceFns` keeps the two cases that are not AST copies: collection generics named as intrinsics, and the members of value-generic type instances, whose symbols are those of the specialisation the bridge still makes (`Ring__V3`, D169). `LlvmBridge` keeps the checker's `calleeSites` for the one reader it has, qualifying the callees of default expressions before they are copied into another package.

## Verification

`scripts/ci/native-backend-self-tests.sh` on a Linux build, and the native via-TIR end-to-end script.
