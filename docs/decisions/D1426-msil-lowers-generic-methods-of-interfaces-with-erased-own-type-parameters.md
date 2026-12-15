# D1426 - MSIL lowers generic methods of interfaces with their own type parameters erased to `object` (docs/70 phase 4c part 24)

**Status:** accepted; implemented (#10043 part 2; with D1425 it closes the "a call of a generic method of an interface" and "a generic function" refusals of the impl members, except the members of generic owners, which stay tracked in #10043).

## Problem

`interface Mapper { func map[U](self: in Self, d: in U): U }` has one slot whose `U` is erased to `object`. The AST lowering boxes a value-typed argument at the call and narrows the result; the TIR lowering refused every call (`Interface` callee with type arguments, 14 refusals) and every impl member with type parameters of its own (14 more), since a function with type parameters and no generic owner had no MSIL type for them.

## Decision

- **Caller half.** `lowerErasedGenericCall` lowers a call through an interface method with type arguments (and a direct call of an `impl` member with them): the receiver and arguments in order, `emitBoxForErased` of each argument whose slot is `object` and whose type is not (a value type boxes, a reference passes as is), `callvirt`, then `emitUnboxFromErased` of the result to the type the call has at the type arguments. A generic interface's generic method (`Conv[Int].conv[U]`) goes through the closed-instantiation call of D1299 with the same boxing (`lowerGenericMethodCallErased`). The code generator registers the methods that have type parameters of their own as callees (they were skipped).
- **Callee half.** A method of an interface or an `impl` with type parameters of its own and no generic owner is lowered with `TParam` of its own parameters as `object` (`TirLowerEnv.erasedOwnParams`, set around the lowering), the type the AST path gives them. A body that needs more of a value of such a type than passing it on (an operator, a call that needs an instance of a generic at it) fails by itself with the reason it does today.

Both halves are in one change so a fixture exercises caller and callee. Members of generic owners that also have type parameters of their own (`Box[T]::$impl(Mergeable)::pickSelf`) are not covered and stay tolerated under "an erased member with type parameters of its own" (D1320, #9923).

## Verification

`scripts/ci/msil-via-tir/iface_generic_methods.l` (15 of 15 from TIR; `Int`, `Long`, `Bool`, a by-value record, `String`, a default interface method, explicit type arguments); `interface_method_generic_self_test.l` lowers 33 of 33 functions under strict mode (14 of 33 before).
