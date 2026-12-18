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
- **Instances of a generic async generator** are a generator class and kickoff synthesised from the instance's typed declaration (`synthesizeGeneratorMsil` with an `AsyncInstShape`, as an async instance has been since D1391), placed with the state-machine classes of the `__TirInstances` rows; the AST copy that D1452 joined them to no longer exists.
- **Lambda defaults.** A strict package does not run `hoistLambdaDefaults` (the `__lyric_lamdef_<n>` thunks of #8302): the typed IR builds the lambda at each call that splices the default, so the thunk would be a function with no typed body.
- **Default thunks.** The typed IR source of a package is rechecked after the `__lyric_default__` thunks are added; the recheck imported `Std.String` as a whole even when the file had no stringified operand and no covariant site, which made `s.indexOf(x)` the `Option[Int]` function instead of the builtin the first check typed. The recheck failed, the source fell back to the one without thunks, and every thunk of such a package had no typed body (it was tolerated before; `Msil.Bridge` has two such functions). The imports are now added only for a file that has show sites or covariant helpers (`pipeTirSourceWithThunks`).
- **F0047** (an untyped module-level `val` whose type the AST lowering predicted wrongly) stands only for a host value the checker cannot type. The checker types a host `SByte`, `Int16` or `UInt16` result `Int` and a `UInt32` result `Long` (D354, `widenedHostIntElem`), the nearest Lyric type each widens to as docs/01 already said, so `val x = BitConverter.ToInt16(...)` is an `Int` with no annotation; `UInt64`, `Single` and `IntPtr` stay unchecked. The AST lowering's F0047 goes with the AST lowering.

## Tests

`msil-via-tir-e2e.sh`: every fixture that expected a fallback is a plain `check_fixture` with every function lowered (`check_fallbacks` is deleted), `long_tail28` lowers 13 of 13, and `strict_refused.l` is removed: no program is refused any more, so nothing pins `I0004` but the census check of each fixture. `genericgen` lowers 3 of 3 with no AST copy, `host_short_val` runs the F0047 case as a positive fixture (its negative test in `msil_codegen_diag_self_test.l` is replaced by a pointer to it), and `tir-builder-shapes-e2e.sh` checks that a carried generic union build has no AST specialisation copy and no fallback. The self-hosted compiler bundle (`make selfhosted-compiler`) builds strict, which is what found the lambda-default and default-thunk families.
