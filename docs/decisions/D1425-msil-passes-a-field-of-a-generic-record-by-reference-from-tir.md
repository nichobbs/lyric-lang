# D1425 - MSIL passes a field of a generic record by reference from the typed IR (docs/70 phase 4c part 23)

**Status:** shipped (#10043: "an out or inout field argument" of a generic record; the issue stays open for the rest)

`bump(a.v)` where `a` is a `GBox[Int]` and `bump` takes `inout Int` fell back to the AST lowering: `lowerByrefArg` looked the field's owner up with `recordOf`, which knows only non-generic records. A generic record's class is a closed instantiation (`GBox`1<int32>`), so the address of its field is the field of that instance: the receiver is narrowed to the closed class and `MLdfldaGeneric` takes the field's address at the receiver's type arguments (`genericRecordInstance`, as a field read and a field assignment of a generic record already do). The field's type at those arguments must be the callee's parameter type; otherwise the call falls back with a reason naming both.

`scripts/ci/msil-via-tir/generic_field_byref.l` (registered in `msil-via-tir-e2e.sh`, 3 of 3 lowered from TIR; 2 of 3 before) passes an `Int` field and a `String` field. `generic_member_calls_self_test.l` and `protected_byref_self_test.l` had the refusal.
