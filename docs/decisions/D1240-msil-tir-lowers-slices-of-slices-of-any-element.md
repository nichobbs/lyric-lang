# D1240: the MSIL typed-IR lowering covers slices of slices of any element (docs/70 phase 4c, part 12, slice 2)

**Status:** accepted; implemented. Extends D1209.

## Context

D1209 lowered `slice[slice[T]]` for a scalar or `String` inner element. `Validation.all` takes a `slice[slice[ValidationError]]`,
whose inner slices are the List-backed form of D1133 themselves, and stayed on the AST path. The review of the D1209 PR asked
for the open case to be tracked.

## Decision

`sliceListElemTy` accepts any `MArray(inner)` element. The elements live in the `List<object>` of D1133 as the slices they are:
a genuine array for an inner element with an array token (cast to its TypeSpec on a read, as D1209), and the inner slice's own
List-backed `object` for any other inner element, which is read without a cast, as every other List-backed slice value is held
in a slot of the array type. The fixture covers `slice[slice[Marker]]`, `slice[slice[Double]]` and `slice[slice[Bool]]`.

## Consequences

`Validation.all` lowers from TIR. A slice of slices of slices is the same representation recursively and follows from the same
rule; it is not covered by a fixture yet.
