# D1312: the bodies of the members of a generic type lower from the typed IR on dotnet (docs/70 phase 4c part 16)

**Status:** accepted; implemented. Follows D1299 (calls on generic types); aligned with the JVM's erased-member rule (D1283, D1302).

## Decision

Under functions-only monomorphisation (D1283) a member of a generic type or of an `impl` of one stays a single generic member: `typeParams` are the owner's, then the member's own, and `ownerParamCount` marks the split. The CLR reifies the owner's parameters, so the member is the method of a generic class and its body is written over `!i`.

`TirLowerEnv.genericOwners` holds the owners whose parameters the member being lowered is written over (read off the type arguments of its receiver, set around `lowerTirFunctionAs`), and `msilTyOf` maps `TParam(owner, i)` of such an owner to `MTypeVar(i)`; the receiver `Box[!0]` is the generic instance by name, so field reads, field writes and calls on it take the generic paths of D1206 and D1299 through the open instantiation. Members with type parameters of their own, or whose body computes on a value of the parameter type, fail with the reason already given for that operation and stay on the AST path. `tryMethodWith` finds the members of an `impl` of a generic target (`tirGenericImplMethodKey`), and the two seams in the code generator no longer skip a member because its type is generic.

## Verification

`scripts/ci/msil-via-tir/generic_members.l` (8 of 9 functions from TIR, the ninth the AST monomorphiser's copy of `readAny`; identical output on both builds; `ilverify` clean): record methods that read and write a `var` field of type `T`, `impl[T] Holder[T]` for a generic record and for a generic union.
