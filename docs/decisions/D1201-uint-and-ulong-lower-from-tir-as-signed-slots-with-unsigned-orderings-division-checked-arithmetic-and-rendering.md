# D1201: `UInt` and `ULong` lower from TIR as signed slots with unsigned orderings, division, checked arithmetic and rendering (docs/70 phase 4c, part 10, slice 7)

**Status:** accepted; implemented. Extends D961. The representation is the AST lowering's (#6756).

## Context

The AST lowering erases `UInt` to `Int32` and `ULong` to `Int64` and picks the unsigned instruction per operand (`spellsUnsigned`). The TIR carries `TPUInt` and `TPULong` as kinds of their own, and the MSIL lowering refused them, so every function with an unsigned local, parameter, result or literal stayed on the AST path (about 25 functions of the dotnet corpus). The checked arithmetic (D163) panics on a carry, a borrow and an unsigned overflow of a product with the same message on every target.

## Decision

`TPUInt` maps to `MInt` and `TPULong` to `MLong`. A literal is the signed slot's bit pattern. The orderings use `clt.un` and `cgt.un` (`<=` and `>=` as the negation of the opposite ordering), `/` and `%` use `div.un` and `rem.un`, equality and the bitwise operators are the signed instructions. The checked `+`, `-` and `*` test a carry (the sum is below an operand), a borrow (the minuend is below the subtrahend), and for a product the 64-bit product of two `UInt`s above `UInt.MAX` or a `ULong` quotient that does not give the other factor back, and panic with `arithmetic overflow: UInt addition` and its siblings. `toString` and `println` box the value as `System.UInt32` or `System.UInt64`, as the AST lowering's unsigned boxing does. The `for` loop over an unsigned range and a range pattern on an unsigned value still fall back with their reasons (they compare signed), as do the conversions and shift builtins of the unsigned types.

## Verification

`msil-via-tir-e2e.sh` (`unsigned`: 9 of 9 functions, identical output on both lowerings, the last call carrying); the borrow, the `UInt` and `ULong` product overflows and the maximum products that do not overflow, each run on both lowerings with the same result.
