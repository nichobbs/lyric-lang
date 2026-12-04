# D964: the MSIL TIR lowering renders scalars as the AST lowering does (docs/70 phase 4c)

Status: accepted; shipped. Slice 7 of the plan of D961.

## Decision

`toString(x)` (the builtin, `x.toString()` and the `toString` calls the builder writes for the parts of an interpolation) is lowered per scalar type to what the AST lowering emits, from tokens the code generator hands over (`TirTokens`): `String` is the identity; `Int`, `Long` and `Char` are `box` then `Object.ToString()`; `Bool` is `true` or `false` in lowercase (not the BCL's `True` and `False`, #5552); `Double` and `Float` store the value in a local, take its address and call `ToString(CultureInfo.InvariantCulture)` (#2462, D155), so the text does not depend on the culture the program runs in; `Unit` is `()` (D271). `println` of a `Double` or `Float` is that string written with `Console.WriteLine(string)`. The unsigned types, `Byte` and every other type stay fallbacks until their slices.

## Verification

`scripts/ci/msil-via-tir/tostring.l` (each scalar, an interpolation with an `Int`, a `String` and a `Double`, `println` of `3.14`, `0.1 + 0.2` and `1.0e10`), run both ways by `msil-via-tir-e2e.sh`: every function lowers from TIR and the output equals the AST build's.
