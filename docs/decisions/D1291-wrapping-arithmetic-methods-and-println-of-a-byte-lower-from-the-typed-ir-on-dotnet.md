# D1291: `.wrappingAdd`, `.wrappingSub`, `.wrappingMul`, `.wrappingNeg()` and `println` of a `Byte` lower from the typed IR on dotnet (docs/70 phase 4c part 15)

**Status:** accepted; implemented. The census over the compiler's self-tests counted twelve functions on the AST path for `the builtin Byte.wrapping*` (and the same builtins on `Int`, `Long`, `UInt` and `ULong` were refused with them), and `println of Byte`.

## Decision

The builder records the four methods as the built-ins `<Type>.wrappingAdd`, `.wrappingSub`, `.wrappingMul` and `.wrappingNeg` (no argument converts, `genericBuiltin`). `Msil.TirLower.lowerWrappingBuiltin` lowers them for `Byte`, `Int`, `Long`, `UInt` and `ULong` whatever the unit's overflow policy (docs/01 section 5, D163): the receiver, the other operand, then the CLR's `add`, `sub`, `mul` or `neg`, which wrap at the slot width (a `UInt` or `ULong` is a signed slot holding the unsigned bits, D1201). A `Byte` is its unsigned value in an `int32`, so its result is reduced with `conv.u1`, as the unchecked `Byte` operators are (D1143). Mixed operand types, which the checker rejects, and any other receiver are refused with the built-in's name.

`println` of a `Byte` is `Console.WriteLine(int)` of the value on the stack, which prints the unsigned value as the AST lowering does.

## Verification

`scripts/ci/msil-via-tir/wrapping.l` (10 of 10 functions from TIR, identical output on both builds): wraps on all five types, a `Byte` modulo 256, `wrappingNeg` of `Int.MinValue` and of `1u8`, an FNV-style `UInt` hash, and `println` of a `Byte` of 200.
