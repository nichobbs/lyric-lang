# D1622: native generic instances and by-value classification come from typed declarations (#8894 slice 3)

**Status:** accepted; partly implemented.

## Context

D1620 and D1621 moved non-generic layouts and signatures to the typed IR.  Generic records, unions and interfaces
were still laid out by resolving the AST field types against an environment of `NType` arguments, and the by-value
classification looked type names up itself (qualified, then bare, first declaration wins).

## Decision

- A generic record, union or interface instance takes its member types from `Lyric.Tir.instantiateTypeDecl` with
  the `Ty` arguments of the instance.  An instantiation the declaration rejects is `N0037`, a compiler bug.
- A value-generic specialisation (`FixedVec__V3[T]`, D169) is the generic declaration with its lengths
  substituted and its type parameters renumbered.
- By-value classification reads typed declarations and finds a type by its symbol, so it no longer depends on
  which same-named declaration was registered first.
- The arguments of a generic interface named by an `impl` come from the typed `impl` block.
- A bare `Self` in an interface signature is `TParam(interface, -1)`, lowered to the erased object pointer.  This
  replaces the comparison with the written signature that D1621 kept.
- The AST type resolution functions of the native backend are removed.
- A `Unit` or `Nat` field is by-value, as `Byte` or `Long` is.  Before, the classification of a declaration kept
  such a record or union on the heap while a lazily laid out generic instance held it by value.

The emitted LLVM IR is otherwise unchanged except for the order of some definitions.

## Still on the AST, with the native alias pass until then

`impl` targets, whose written spelling names the methods and the reachability keys.
