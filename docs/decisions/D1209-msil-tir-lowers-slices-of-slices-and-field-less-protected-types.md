# D1209: the MSIL typed-IR lowering covers slices of slices and protected types with no fields (docs/70 phase 4c, part 12, slice 1)

**Status:** accepted; implemented. Extends D1133 (slices of class elements in the AST lowering's List-backed form) and D976.

## Context

Part 11's census of the ecosystem libraries left a handful of real lowering gaps, each one function. Two are the same shape as
work already done: a `slice[slice[T]]` parameter, local or literal (`Validation.all`), and the construction of a protected
type that declares no fields (`Ui.Host::InstanceLock`).

## Decision

A slice whose element is a slice of a scalar or `String` is the List-backed form of D1133: a `List<object>` behind a signature
slot of type `object` (`bufMsilTypeSigSlot` already writes an array with no real element token as `object`), each element the
genuine `T[]` array the inner slice is. `sliceListElemTy` accepts `MArray(inner)` for an inner element with an array token,
literals build the `List<object>` of the inner arrays, `length` and `for` read it through `IList`/`ICollection`, and an index
read or a loop variable casts the `object` to the inner array with its TypeSpec (`emitListSliceElem`, a function of its own:
`emitUnboxFromErased` also serves the erased delegates, where a slice may be List-backed and is deliberately not cast).

`externOf` returned `ExNone` for a record layout with no fields, so the construction of a protected type with no fields
fell back. The construction is checked against the layout's field count (`lowerConstruct`), which makes the extra
`fields.count > 0` guard unnecessary: it is removed.

A slice of slices of a class or of another slice (`slice[slice[Rec]]`) keeps its AST representation question open: the inner
value there can itself be List-backed and is not cast.

## Consequences

`scripts/ci/msil-via-tir/slice_of_slices.l` pins both shapes (output identical on both lowerings, 3 of 3 functions lowered).
`slice.toList` (no List-from-collection constructor token) and `func(): Never` converted to `func(): Unit` (a different
delegate shape on MSIL) remain gaps.
