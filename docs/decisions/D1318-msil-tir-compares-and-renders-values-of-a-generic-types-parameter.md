# D1318: the MSIL TIR lowering compares and renders values of the type parameter of a generic type's members (docs/70 phase 4c, part 17, slice 5)

**Status:** accepted; implemented. Extends D1312 (members of generic types) and D1314.

## Context

D1312 and D1314 lowered the bodies of the members of generic types, with the owner's parameters as the class's `!i`, for bodies that move `T` values and (D1314) capture them in lambdas. A member that compares two `T` values (`self.v == other.v`) or renders one (`toString(self.v)`) still fell back (`an operator on param(...)`, `toString on param(...)`).

## Decision

`==` and `!=` on two values of a type parameter of the enclosing generic type are `Object.Equals` over the two boxed values, and `toString` of such a value is the null-safe `Object.ToString()` of its box (`()` for a `null`): both box through the bare-VAR TypeSpec (`MBoxTypeVar`, D1314), a real box for a value-type instantiation and a no-op for a reference type, exactly as the AST lowering's `BEq`/`BNeq` and `emitStackValueToStringMsil` do. Members with type parameters of their own, and the calls of them, stay on the AST path (the shape agreed with 4b part 15 in D1283 and D1302 is not implemented).

## Verification

`scripts/ci/msil-via-tir/generic_members.l`: 14 of 15 functions from TIR (12 of 13 before), the other being the AST monomorphiser's copy of `readAny`; output identical on both paths.
