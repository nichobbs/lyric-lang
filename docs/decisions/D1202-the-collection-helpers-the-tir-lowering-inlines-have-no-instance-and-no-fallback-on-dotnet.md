# D1202: the collection helpers the TIR lowering inlines have no instance and no fallback on dotnet (docs/70 phase 4c, part 10, slice 9)

**Status:** accepted; implemented. Extends D1120, D1144 and D1166.

## Context

`Tir.Mono` makes an instance of every generic function at its type arguments, including the stdlib's `newList[T]`, `newListWithCapacity[T]`, `newMap[K, V]`, `tryGetValue[K, V]`, `dictGetKeys[K, V]` and `dictGetValues[K, V]` over the host collections. The TIR lowering inlines each of them at its call sites (`lowerCall`, `lowerStdGeneric`), so nothing calls an instance as a function, yet each instance was built, refused with `an extern stub: a parameter or result that is a List or Dictionary host type` (D1166: its header would promise a concrete collection the erased stub body does not make) and counted. The census of the dotnet CI corpus listed 77 such instances (50 in `Std.String`'s closure, 27 in `Std.CollectionsHost`) among the 88 refusals of that reason, hiding the 11 that matter (user-declared `ListOf[T]` aliases).

## Decision

An instance of one of these helpers is not made and not counted. A call site the lowering cannot inline fails by itself with `a call of a function the code generator does not know` and its function falls back, so nothing is lost; nothing about the AST path changes (its copies stay). The refusal of an instance with a concrete collection in its signature stays for every other stub, and is the work item for the user-declared `ListOf[T]` aliases.

## Verification

`msil-via-tir-e2e.sh`; the census of `TypedFfiDelegateSelfTest` keeps its 11 `ListOf[T]` stubs as the only refusals of the reason.
