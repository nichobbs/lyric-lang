# D1145: `String + scalar` and `default()` at reference types are lowered from TIR on dotnet (docs/70 phase 4c, part 8, slice 4)

**Status:** accepted; implemented. Extends D964 and D1121.

## Context

`s + n` with a scalar `n` is accepted by the checker and the AST lowering's `+` on a `String` converts the right operand to its text before `String.Concat`; the TIR lowering required both operands to have the same type ("an operator on operands of different types: String and Int", 23 functions). `default()` at a concrete `List[T]` or `Map[K, V]`, a generic class, a host class or a tuple is `null` on the AST path; the TIR lowering refused every type but a scalar, a `String`, a class and an array (68 functions, among them every instance `Tir.Mono` makes of `mapGet` at a `List` value, whose body starts from `var value: V = default()`).

## Decision

`String + x` where `x` is a scalar other than `Unit` lowers the `String`, then `x` through `lowerToString` (the text the AST lowering gives it: `true` and `false` in lowercase, floating point in the invariant culture) and `String.Concat`. `default()` at `MConcreteList`, `MConcreteMap`, `MGenericInst`, `MGenericInstByName`, `MClassRef` and `MTuple` is `ldnull`. A value-type result (`MValueTypeRef`, `MValueTypeGenericInst`) still needs the AST lowering's scratch local and `initobj` and stays a counted fallback.

## Verification

`scripts/ci/msil-via-tir/strcat.l`: `String +` an `Int`, `Long`, `Char`, `Bool` and `Double`, and `mapGet` at a `List` value found and missing; every function (including the `mapGet` instance) lowers from TIR with output identical to the AST build.
