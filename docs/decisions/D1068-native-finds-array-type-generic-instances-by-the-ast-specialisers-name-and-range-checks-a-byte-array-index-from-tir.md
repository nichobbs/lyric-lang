# D1068: native finds a generic instance at an array type by the AST specialiser's name and range checks a Byte array index from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1067).

## Context

The code generator matches each TIR generic instance to the AST specialiser's copy of the function by the copy's name (`ident__Int`), built from the instance's type arguments by `LlvmTir.tirAstTypeKey`. That key had no case for an array, so `ident[array[4, Int]]` found no copy by name and the AST specialiser's `ident__ArrV4_Int` stayed on the AST path ("no TIR body"). `arrayIndexValue` refused every index that was not an `Int` or a `Long`, so a `Byte` index stayed on the AST path too.

## Decision

1. `tirAstTypeKey` spells `array[n, T]` at a known length `ArrV<n>_<key of T>`, as `Lyric.Mono.typeExprKey` does.
2. A `Byte` array index is zero-extended to `Int` and then checked and used like an `Int` index.
3. `zeroElemOk` (D1067) stops at depth 8, like `aggEqOk`.

## Consequences

`fixed_array_self_test.l` has no fallback on native. The remaining census is other owners' groups.
