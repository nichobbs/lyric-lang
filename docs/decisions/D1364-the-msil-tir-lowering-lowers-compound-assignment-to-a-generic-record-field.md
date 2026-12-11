# D1364: the MSIL TIR lowering lowers a compound assignment to a field of a generic record (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D1203 (compound assignment to a field of a non-generic record) and #7663 (the TypeSpec-parented field store of a generic record).

## Problem

`lowerGenericRecordFieldSet` refused every operator other than `=` ("a compound assignment to a field of a generic record", #9923), so a function doing `c.v += 1` on a `Cell[Int]` stayed on the AST path.

## Decision

The receiver is narrowed to the closed instance once and duplicated; the field is read through `MLdfldGeneric` with its declared (open) type, the operand and the operator are applied as for a field of a non-generic record (`lowerArith`, `String +=` as a concatenation), and the result is stored through `MStfldGeneric`. A compound assignment on `Bool` or `Char`, on a `String` with another operator, and on a distinct or range type of the field stays refused.

## Verification

`scripts/ci/msil-via-tir/generic_field_compound.l` (4 of 4 from TIR: `Int +=`, `Long *=` and `String +=` on `Cell[T]`).
