# D1105: Extern (host) types of no type arguments are parameter, result, local and field types of TIR-lowered functions on dotnet (docs/70 phase 4c, part 6, slice 2)

**Status:** accepted; implemented. Extends D961; calls of host members are a later slice.

## Context

`msilTyOf` had no answer for a `TExtern` that is not a host `List` or `Dictionary`, so every function with a `StringBuilder`, `DateTime`, `TimeSpan`, `JsonElement` or `HttpClient` parameter, result, local or record field stayed on the AST path (docs/66). The AST lowering types such a declaration from the build's `extern type` table by the alias name: a struct or enum is `MValueTypeRef` (a `valuetype` TypeRef), a class `MClassRef` (a `class` TypeRef), a closed generic instantiation `object` (docs/66 gap 1a), and a type of a Lyric package of the build is a class of that package. The header check of the TIR seam compares the TIR types with the AST lowering's registered ones, so the TIR lowering must produce exactly those.

## Decision

1. **`TirLowerEnv.hostTy`** maps a host type's CLR name to its MSIL type by the AST lowering's own rules (`hostTypeMsil` in the code generator, the same TypeRef interning and the same value-type test as `typeExprToMsilCtx`), so a TypeRef row is made only for a type a lowered function uses. A name that no `extern type` of the build declares, a type of a Lyric package (`Lyric.*`) and a host type with type arguments other than the `List` and `Dictionary` the lowering handles are not covered: the function falls back with the reason.
2. **Values only pass through.** A TIR-lowered function can take, return, store in a local or a record field, compare for the branch of an `if`, and hand to another function a value of such a type. A call of a member of a host type (`Callee.Extern`, `import extern` constructors and properties) is still "a call of this kind": the function that calls the member stays on the AST path and is counted.
3. A value type as an element of an erased delegate (`Func`N<object,...>`) needs the box token of the struct, which the lowering does not have yet; a lambda or function value over such a type falls back.

## Verification

`scripts/ci/msil-via-tir/externtypes.l` passes a `StringBuilder`, a `DateTime` and a `TimeSpan` through six TIR-lowered functions (parameters, results, a record with both fields, an `if` producing a struct) while the AST-lowered `main` makes and uses them; it runs both ways in `msil-via-tir-e2e.sh` with the same output, and `make ilverify` reports no error with the switch on.
