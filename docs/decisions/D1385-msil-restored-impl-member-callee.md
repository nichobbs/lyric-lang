# D1385 - a call of an `impl` member of a restored record has a callee in the MSIL typed-IR lowering (docs/70 phase 4c part 19)

**Status:** shipped (census finding #10014)

The AST lowering finds a restored record's `impl` members under the record's own methods (`registerRestoredRecordMethod`: `<record>/<name>/<arity>` and `<record>/<name>`, parameters as `#<i>`). The typed-IR lowering's extern table only read a member key of the form `Pkg::Owner::name(...)` (`tirMethodKey`), so a call `transport.send(payload)` of `Pkg::Owner::$impl(Iface)::send(String)` had no callee and a strict package refused the function (I0004, `lyric-mcp` tests). `externCaseMsil` now reads the `$impl` key (`tirImplMethodKey`) and looks the member up exactly as it does a method of a restored record or interface (`externMemberMsil`, the former body of `externMethodMsil`). `scripts/ci/msil-via-tir-restored` calls an `impl` member of a restored record (`Echo.send`) and requires the same output from both lowerings and no fallback besides the AST copies.

Only a member of another package is looked up this way: the members of the build are the unit's own callees, and a protected type's are registered differently (`protected_iface_impl_self_type_nested_self_test.l` caught a `Self` result resolved through the record registration).

`lyric-mcp` tests pass under `LYRIC_MSIL_TIR_STRICT=1`.
