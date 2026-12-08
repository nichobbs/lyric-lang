# D1206: the MSIL TIR lowering lowers generic records of the build as types, constructions and field reads (docs/70 phase 4c, part 11, slice 4)

**Status:** accepted; implemented in part (assignment, `.copy`, patterns and generic records of other packages stay on the AST path). Extends D975 and docs/43.

## Context

A generic record declared in the build is a generic TypeDef named `<class>`<arity>` that the AST lowering instantiates by name (docs/43, D-progress-453): `MGenericInstByName` for the type, `MNewobjGenericByName` for a construction, a cast to the closed instance and a TypeSpec-parented field reference for a read. The TIR lowering refused every function that had one as a parameter, result or local, and every call that built or read one: 13 in `unsigned_typed_ops_self_test` (`Cell[UInt]`, `Box[ULong]` and `Cell[Int]` alike), and every instance `Tir.Mono` makes of a generic function over a generic record.

## Decision

`TirLowerEnv.externOf` answers `ExGenericRecord` for a record the code generator registered with constructor parameters (`genericCtorParams`, which only in-bundle generic records have): its class, arity, declared field names and open field types (`MTypeVar` for a type parameter). The lowering then maps an instance `R[A, B]` to `MGenericInstByName(R`2, [A, B])` over the MSIL types of its arguments, builds it with `MNewobjGenericByName` (each field value checked against the field's type at the instance's arguments, a `Unit` value being the `null` of an `object` slot, as for the cases of a generic union) and reads a field with `MCastclassGeneric` and `MLdfldGeneric` carrying the field's declared open type. Field assignment, `.copy`, record patterns and the generic records of other packages are not covered and fall back with their reasons.

## Verification

`msil-via-tir-e2e.sh` with the fixture `generic_records` (5 of 5 from TIR; `Box[Int]`, `Pair[Int, String]`, `Box[UInt]`); the `fallbacks` fixture now pins a fixed-size array parameter as its fallback; the census of `unsigned_typed_ops_self_test` goes from 40 to 51 of 79 with 17 tests passing.
