# D969: the MSIL TIR lowering assigns to record fields and reads `String.length` (docs/70 phase 4c)

Status: accepted; shipped. Slice 12 of the plan of D961.

## Decision

`recv.f = v` and `recv.f op= v` on a field of a non-generic record (one of the unit's or of another package, D962 and D963) lower to the receiver, the value and `stfld` of the registered FieldDef token. A compound assignment evaluates the receiver once, into a local, reads the field through it, applies the operator of `lowerArith` (so D163's overflow panics apply to `Int` and `Long`) or `String.Concat` and stores. The value must have the field's registered MSIL type, as for a construction; a compound assignment on `Bool` or `Char` is a fallback. `String.length` is `callvirt String.get_Length`. Assignment to a place that is neither a local nor a record field (an index, a module `var`) stays a fallback.

## Verification

`scripts/ci/msil-via-tir/fields.l` (a `ref record` with `Int`, `String` and `Double` fields assigned, added to and multiplied, and `String.length` of a field), run both ways by `msil-via-tir-e2e.sh`: every function lowers from TIR and the output equals the AST build's.
