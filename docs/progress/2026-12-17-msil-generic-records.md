# MSIL via-TIR: generic records of the build (D1206)

docs/70 phase 4c, part 11, slice 4. A generic record declared in the build lowers from TIR as a type (`MGenericInstByName`), a construction (`MNewobjGenericByName`) and a field read (`MCastclassGeneric` + `MLdfldGeneric`); `unsigned_typed_ops_self_test` goes from 40 to 51 of 79 functions from TIR. Field assignment, `.copy`, record patterns and the generic records of other packages stay on the AST path. Fixture `scripts/ci/msil-via-tir/generic_records.l`; the `fallbacks` fixture pins a fixed-size array parameter instead.
