# D1296: `recv.field = value` on a generic record lowers from the typed IR on dotnet (docs/70 phase 4c part 15)

**Status:** accepted; implemented. Fifteen functions of the compiler's self-tests (`generic_record_var_field_self_test.l`) stayed on the AST path with `a field assignment of ...MyBox`.

## Decision

A field read of a generic record of the build narrows the receiver to the closed instance and reads through a TypeSpec-parented MemberRef (`MCastclassGeneric`, `MLdfldGeneric`, D1206). `lowerFieldAssign` looked the receiver's record up among the non-generic ones only. For a generic one (`externOf` gives `ExGenericRecord`) `lowerGenericRecordFieldSet` now does the write analogously: the receiver, narrowed to the closed instance, the value (its MSIL type must agree with the field's declared type at the instance's arguments), then `MStfldGeneric` with the field's open type (#7663). A compound assignment to such a field stays on the AST path with its own reason.

## Verification

`scripts/ci/msil-via-tir/genfieldset.l` (identical output on both builds; the only fallbacks are the AST middle end's copies of the generic, which have no TIR body): a write in an instance of a generic function at `Int` and `String`, through a `val` binding at a concrete instance, and a read-modify-write of a second field.
