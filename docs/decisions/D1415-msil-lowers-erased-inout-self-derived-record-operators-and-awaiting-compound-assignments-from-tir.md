# D1415 - MSIL lowers an erased `inout Self`, derived record operators and an awaiting compound assignment from the typed IR (docs/70 phase 4c part 23)

**Status:** shipped (#10043, #10044 and #10047 each lose one family of refusals; the issues stay open for the rest)

Three shapes the strict-mode census of the compiler's self-tests found (D1403) lower from the typed IR instead of falling back to the AST lowering:

- **An `out` or `inout` argument whose class is not the parameter's `object&`.** An interface method that takes `Self` by reference has its slot erased to `object&` on MSIL (#7783). A call passes a temporary of the parameter's type, loaded from the caller's local for `inout`, and after the call narrows the temporary back to the class and stores it into the local (`ElemWriteBack` kind 1, `erasedByrefTemp`); a call that panics stores nothing. Only a local that is not captured takes this path: a captured local lives in a heap cell a closure writes during the call, and a field may be reached by the callee another way (`h.v.stepInto(h.v, h)`), so a copy written back afterwards would overwrite the callee's write; those stay on the AST path (found by `closure_captured_var_byref` and `inout_aliasing`, CI of #10057). The callee side keeps the signature's `object&` for the parameter, records the class in `LCtx.erasedByref`, and narrows each load through the pointer (`loadLocal`); a store needs no conversion.
- **Operators derived for a record** (`@derive(Add, Sub)`, a homogeneous numeric record of `Int`, `Long`, `Double` or `Float` fields). `a op b` and a compound assignment to a local build a new record, each field the operator applied to the fields of the operands in declaration order (`derivedRecordLayout`, `emitDerivedRecordArith`), as the JVM lowering does. An instance of a bounded generic (`where T: Add`) at such a record is therefore lowered.
- **A compound assignment to a local whose value awaits** (`t += await f()`). The await-hoist pass binds the value to a temporary first, so the read of `t` is not an operand on the evaluation stack across the suspension.

Not changed: a derived operator on a record with other field types, on a generic record or on a field or element place keeps its reason and falls back; a captured `out` or `inout` parameter is still refused.

`scripts/ci/msil-via-tir/erased_inout_derived.l` (registered in `msil-via-tir-e2e.sh`) checks the output of the AST and the TIR builds is the same. Under `LYRIC_MSIL_TIR_STRICT=1`, `inout_self_param`, `bounded_generic_ops` and `impl_self_spelling` build and pass.
