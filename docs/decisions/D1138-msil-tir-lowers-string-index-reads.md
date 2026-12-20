# D1138: `s[i]` on a `String` is lowered from TIR on dotnet with the AST lowering's surrogate guard (docs/70 phase 4c, part 7, slice 6)

**Status:** accepted; implemented. Extends D961.

## Context

An index of a `String` (`IkString`) was a counted fallback with 33 uses in the compiler and standard library closure. The AST lowering reads `String.get_Chars(int32)` and then checks that the unit is not a surrogate half (docs/01 section 2.1, D-progress-1006): a lone surrogate is not a `Char`, so the read fails like an index out of range does, with `IndexOutOfRangeException`.

## Decision

The TIR lowering emits the same read and the same guard (`dup`, `- 0xD800`, unsigned compare with 2048, branch over a `throw` of `IndexOutOfRangeException(<the AST lowering's message>)`), with forward branches only so it is valid under operands of an enclosing expression. The `get_Chars` token, the exception constructor and the message are `TirTokens` fields filled from the code generator's own (`tokStringGetChars`, `systemExcCtorTokenMsil`, `stringIndexSurrogateMessage`), not copies.

## Verification

`scripts/ci/msil-via-tir/stringindex.l` reads in range on both lowerings and panics out of range with the same exception; both functions lower from TIR.
