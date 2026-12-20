# D1227: the interface carries the bodies of members of generic impls (docs/70 phase 5b, part 3 slice 3)

**Status:** accepted; implemented on the interface side. Extends D1172 (impl declarations) and D1226 (member bodies). No format change; accepted by the coordinator.

## Context

D1226 carries the bodies of members of generic types. A member of a generic `impl` (`impl[T] Sized for Box[T] { func size(self: in Box[T]) ... }`) had no method declaration in the interface, so its body had nothing to hang on: D1172 records only the impl and, for a non-generic impl, the members that declare a default.

## Decision

1. For an `impl` with generic parameters whose target type the package declares `pub` (the condition of D1172), every member with a body is a method declaration nested under the impl's DefPath: kind method, visibility public, the member's signature over the impl's parameters and its own, with the impl's target as `Self`.
2. `buildMemberBodies` also builds the members of such impls. A generic member of a non-generic impl has no declaration and is not built.
3. `readCarriedBody` reads an impl member as it reads a type member (D1226): the owner's parameters are the impl's (`IfDImpl.typeParams`), `ownerParamCount` is their count, and a receiver the member does not write is the impl's target type, renumbered to the member's symbol like the signature.
4. No format bump. A reader that does not use bodies sees extra method declarations under the impl and ignores them: `Lyric.IfaceItems` rebuilds the same items (`iface_items_self_test.l`), and the census stays at parity (compiler bundle 115 of 115).
