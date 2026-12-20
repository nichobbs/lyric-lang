# D1420: the members of a per-value protected class are the one generic member, lowered from the typed IR with the value bound (docs/70 phase 4b part 22)

**Status:** accepted; implemented. Family 2 of D1125; extends D1262 (calls of a per-value class) and D1339 (protected types over a type and a value).

## Problem

A protected type over a value parameter (`Ring[N: Nat]`, `Slots[T, N: Nat]`) is a class per value on the JVM (`Ring__V3`, `Slots__V2`): arrays are sized by `N` and `N` is read in member bodies. The typed IR has the one generic member (`Ring.push`), so `tirFirstProtectedMember` skipped every `__V` class and the members stayed on the AST lowering.

## Decision

The JVM erases array lengths and the type's own value parameter is the only thing the members of two classes differ by. `Jvm.TirLower.tirTryProtectedMemberAt` lowers the one generic member once per class with `TirLowerEnv.valueBinding` set to the class's value and the value parameter's position among the type's parameters. Under the binding: a read of the parameter (`XValueParam`) is the value as a literal of the parameter's type; `array[N, T]` has the class's length where a bound is needed (indexing, the zero array); the type applied to its own value parameter (`Ring[N]`, the receiver) is the class `Ring__V3`, a type parameter beside it (`Slots[T, N]`) stays erased. `tirFirstProtectedMember` takes the class's base type and value from the class name (`perValueClass`); a class over more than one value stays on the AST path.

## Verification

`protectedvalue.l` (9 of 9 functions from TIR) and `valueprotected.l` (7 of 7), identical output on both lowerings; both counted 3 of 3 and 1 of 1 before, with the members silently on the AST path.
