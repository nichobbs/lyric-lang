# D1366: the MSIL TIR lowering passes a slice of classes through an erased function value (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1133 (slices of records and unions in the AST lowering's List-backed form) and D979 (the delegate ABI).

## Problem

A function value of an erased delegate (`Func<object, ..., object>`) that takes or returns a `slice[Entry]` of records had its object read back through `emitUnboxFromErased`, which refused every slice but a scalar one ("a slice passed through an erased function value", #9923): `ProductCatalog.Wire.registerProductService`, which passes a gRPC handler `(slice[Byte], slice[GrpcMetadataEntry]) -> Result[...]`, stayed on the AST path.

## Decision

A slice whose element is a record, union or other class is the AST lowering's `List<object>` behind a `T[]`-typed signature (D1133), so the object read back is the value itself: `castObjectToMsil` leaves it unnarrowed, and `emitUnboxFromErased` does the same. A slice of scalars or strings still narrows to its genuine array through the copy of `narrowSliceInto`, and with operands on the evaluation stack (where the copy cannot run) it stays a fallback.

## Verification

`scripts/ci/msil-via-tir/erased_slice.l` (3 of 3 from TIR: a function with a `slice[Byte]` and a `slice[Entry]` parameter and a `Result[slice[Byte], String]` result, passed as a delegate and called through it).
