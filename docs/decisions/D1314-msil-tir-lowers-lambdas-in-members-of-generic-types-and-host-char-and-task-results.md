# D1314: the MSIL TIR lowering hosts lambdas of generic-type members in generic closure classes, and lowers host `Char` and `Task` results (docs/70 phase 4c, part 17, slice 1)

**Status:** accepted; implemented. Extends D1312 (members of generic types), D1104 (closures) and D1134 (host calls); mirrors the AST lowering's #8284.

## Context

D1312 lowered the bodies of the members of generic types and of their `impl`s with the owner's parameters as the class's `!i`, but a lambda in such a member fell back (`a lambda in a member of a generic type`): the closure and cell classes of the typed-IR lowering are plain classes, so a capture or a parameter of type `T` had no legal field type. The census of the compiler and standard library closure also listed host calls whose result is a `Char` (`Char.ToUpperInvariant`, `Convert.ToChar`; the surrogate guard needs a label, which the shared plan could not own without a function context) and host calls whose result is a `Task<T>` the AST lowering's signature types as `object`.

## Decision

- **Generic closure and cell classes.** In a member of a generic type of `n` parameters, the closure class of each lambda and the heap cell class of each captured `var` are generic over `T0..T(n-1)` (`MRecord.generics`, named with the arity suffix by `lowerMRecord`, as the AST's hosted closure classes are). Inside the member the class is instantiated at the open arguments `!0..!(n-1)`: `newobj` is `MNewobjGenericByName`, a capture field is read and written through `MLdfldGeneric`/`MStfldGeneric` (and `MLdfldaGeneric` for the address of a cell's value), the delegate is built over `MLdftnGeneric`, and a local or field that holds a cell has the open instantiation as its type. The cell class key carries the arity, so a cell of `T` in a generic member and one in a plain function never share a class. `TirLowerEnv.genericArity` holds the owner's parameter count while the member is lowered.
- **`T` through an erased slot.** A `T` value crossing the uniform `Func`/`Action` ABI is boxed and unboxed with `box !i` and `unbox.any !i` (new instructions `MBoxTypeVar` and `MUnboxAnyTypeVar`, whose bare-VAR TypeSpec is built at lowering time and shared with the AST lowering's `boxIfNeededMsil` and `castObjectToMsil`): a real box for a value-type instantiation, a no-op for a reference type.
- **Owner state is saved and restored** around the lowering of a member, not cleared, and the `TParam` index is checked against the owner's arity (the review suggestions deferred from part 16).
- **Host `Char` results.** A plan made with no function context carries the `OverflowException` constructor and the message token of the surrogate guard (`HostCallPlan.charGuardCtor`, `charGuardMsg`), and the TIR lowering emits the guard with its own labels, so `Char.ToUpperInvariant`, `Char.ToLowerInvariant` and `Convert.ToChar` lower from TIR and throw what the AST path throws.
- **Host reference results typed `object`.** A host call whose plan result is a reference type (a closed generic class such as `Task<HttpResponseMessage>`, a class, a string) lowers where the signature the AST lowering gave the function says `object`: widening a reference needs no instruction.

## Verification

`scripts/ci/msil-via-tir/generic_members.l` (12 of 13 functions from TIR, was 8; the 13th is the AST monomorphiser's copy of `readAny`): a counting lambda over a captured `var` of type `Int`, a cell of type `T`, a nested lambda that captures a `T`, run on a `Box[Int]` and a `Box[String]`, with identical output on both paths. `hostcalls.l` calls `Char.ToUpperInvariant`.
