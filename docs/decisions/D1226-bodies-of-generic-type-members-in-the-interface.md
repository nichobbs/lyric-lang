# D1226: the interface carries the bodies of members of generic types (docs/70 phase 5b, part 3 slice 2)

**Status:** accepted; implemented on the interface side. Extends D1175; the consumer side (specialising a member) is 3c's. Agreed with 3c part 11.

## Context

D1175 carries the body of a generic function so a consumer can specialise it. A method of a generic record, union or protected type has the same need, but its body is written over the owner's type parameters and reads a receiver the signature does not always list.

## Decision

1. `buildMemberBodies` builds each member with a body of a generic type, and each generic member of any type, as the builder makes it (`buildMember`), and records its body on the member's method declaration under the member's DefPath. `impl` members are not covered: the interface declares no method for a generic `impl`'s member yet (next slice).
2. `IfBody.paramLocals` lists the builder's parameters, so for a member whose receiver is implicit (protected types, some members) it has one more local than `IfDFunc.params`, the receiver first. A member that writes `self` as a parameter has equal counts.
3. `readCarriedBody` rebuilds the `TFnDecl` as the builder makes it: `typeParams` are the owner's then the member's, `ownerParamCount` is the owner's count, an implicit receiver is `self: in Owner[..]` first, and every type parameter is owned by the member's symbol with continuing indices. The interface's signature types name the owner's parameters as the owner's own (`TParam(owner, i)`) and the member's from 0, so they are renumbered to the body's convention.
4. No format change: `IfBody` is unchanged; a reader of an earlier interface sees no body on a method. The census stays at parity (compiler bundle 115 of 115).
