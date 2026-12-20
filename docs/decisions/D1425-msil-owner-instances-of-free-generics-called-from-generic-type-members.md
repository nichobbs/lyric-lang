# D1425 - MSIL lowers a free generic called from a member of a generic type as an owner instance (docs/70 phase 4c part 24)

**Status:** accepted; implemented (#10043 part 1; the issue stays open for part 2, D1426). Extends D1320 (instances of members with type parameters of their own) and D1283.

## Problem

`Box[T].echo(self) = ident(self.v)` calls the free generic `ident` at `T`, the parameter of its own class. `Tir.Mono`'s functions-only policy keeps a call whose arguments mention a caller's parameter generic (the member's body is one erased body), so the TIR lowering refused it ("a call of a generic function", about 25 refusals in the census of D1403). The AST path specialises such a call into a `__spec_Box_ident` method of the record. On MSIL `T` is the class's reified `!0`, so the instance has to live where `!0` is in scope.

## Decision

Under MSIL's policy (`monoBundleFunctionsOnlyOwnParams`), a call of a free generic made inside a member of a generic type, or inside such an instance, at arguments whose only parameters are that type's (`ident[param(Box,0)]`) has an instance, the **owner instance**. `Tir.Mono` records the owner and its parameter count on `InstanceInfo` (`ownerOf`, `ownerArity`); the instance body keeps `TParam(Box, 0)`, so instances called from an owner instance (`pair` calling `ident`) are owner instances of the same type.

The bridge hands them to `tirInstancesMsil` apart from the ordinary instances (`MsilTirBundle.ownerInsts`). Each is a **static method of a generic class** `<home>.__TirOwner_<n>` over the owner's parameters (one class per package and owner), lowered by `lowerTirOwnerInstance` with the owner's `TParam`s as the class's `!i` (the state a member of the type is lowered under). A call is `MCallStaticGeneric`, a `call` of a MemberRef parented at the open instantiation `__TirOwner_<n>`1<!0..>` with the method's VAR-form signature; `MRecord` methods flagged static get a static signature. Candidates are lowered in the same rounds as the other instances: one that fails is dropped and its callers fall back, as an ordinary instance's.

### Deviation from the coordinator's plan

The plan placed the instances on the owning record's TypeDef (Pass 1 registers a MethodDef row per owner instance after the record's own methods). A MemberRef resolves a method by name and signature, so a sibling generic class needs no change to the row accounting of Pass 1 (which assigns every later type's tokens) and reuses the generic closure and cell classes' machinery (`generics = ownerGenericNames`). Observable behaviour is the same. MVAR generic methods stay docs/43 Q-GEN-002.

## Verification

`scripts/ci/msil-via-tir/owner_instances.l` (registered in `msil-via-tir-e2e.sh`): `Box[T]`, `Other[T]` members calling `ident` and `pair` (which calls `ident`), at `Int` and `String`; every function lowered from TIR; output identical to the AST build.
