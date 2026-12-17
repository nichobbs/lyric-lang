# D1489: the MSIL typed-IR lowering tolerates no fallback reason in strict mode (docs/70 phase 4c step 2)

**Status:** accepted; implemented. Follows D1404 (strict mode for every package), D1485 and D1488.

## Context

`strictTolerated` named four fallbacks that strict mode accepted because the lowering could not cover them: "no TIR body", "an extern stub: no TIR body", "an erased member with type parameters of its own" and the #7602 interface call (removed by D1488). Emptying it is what makes the AST lowering deletable (step 3).

## Decision

`strictTolerated` is deleted: every fallback of a strict package is `I0004`. What each reason covered:

- **AST specialisation copies (no TIR body).** A strict package skips the AST monomorphiser; its single-file builds do too (they set `skipAstMono`, drop the erased own members as D1485 does for a project, and mark the AST bodies dead so that a call of a generic the AST no longer copies is a discarded diagnostic, not a panic: `deadAstBodies`). The copies no longer exist, so the census has no function without a body.
- **Functions the AST elaborator synthesises.** The `__lyric_range_<n>` helpers of range-typed compound assignments (D1254) are dropped with the AST bodies (`pipeDropRangeHelpers`): the typed IR checks the range inline.
- **Members of per-length protected classes (`Ring__V3`, `Slots__V2`).** They lower from the type's one generic member with the value parameter bound to the class's value, as on the JVM (D1420): `TirLowerEnv.valueBinding`, the length read of an `array[N, T]`, an `XValueParam` read, the class's record and generic record for a field read or write.
- **The erased member** is not built in a strict package (D1485), and **`==` on arrays of maps, sets, tuples and lists** compares the elements by structure (#10149).

## Tests

`msil-via-tir-e2e.sh`: every fixture that expected a fallback is a plain `check_fixture` with every function lowered (`check_fallbacks` is deleted), `long_tail28` lowers 13 of 13, and `strict_refused.l` is removed: no program is refused any more, so nothing pins `I0004` but the census check of each fixture. Open: the F0047 module value (`msil_codegen_diag_self_test.l`), whose type the AST lowering predicts.
