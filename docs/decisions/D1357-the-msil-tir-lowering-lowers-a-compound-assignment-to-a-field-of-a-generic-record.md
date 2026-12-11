# D1357: the MSIL TIR lowering lowers a compound assignment to a field of a generic record (docs/70 phase 4c part 18)

**Status:** accepted; implemented. Extends D1206 and the field assignment of D969.

## Problem

`c.n += 5` on a field of a generic record (`ref record Cnt[T]`) stayed on the AST path ("a compound assignment to a field of a generic record"); only a plain assignment lowered.

## Decision

`lowerGenericRecordCompound` holds the receiver, closed with `castclass` at the instance's arguments, in a local, reads the field through the closed instantiation (`ldfld` on the TypeSpec-parented MemberRef), applies the operator with the operand rules of the non-generic case (`lowerCompoundOperand`; `String +=` concatenates; `Bool`, `Char` and a distinct `String` are refused) and writes the field back with `stfld`.

## Verification

`scripts/ci/msil-via-tir/generic_compound.l` (2 of 2 from TIR; output identical to the AST build): `Int` `+=`, `-=`, `*=`, `Long` `+=` and `String` `+=` on a `Cnt[String]`.
