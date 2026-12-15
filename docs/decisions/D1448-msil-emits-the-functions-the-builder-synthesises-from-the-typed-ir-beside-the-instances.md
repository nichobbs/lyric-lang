# D1448 - MSIL emits the functions the builder synthesises, `__lyric_eq_P`, from the typed IR beside the instances (docs/70 phase 4c part 25)

**Status:** accepted; implemented (the `__lyric_eq_*` refusals of `structural_equality_self_test`).

## Decision

`a == b` written at a type parameter reaches the typed IR as one `IoEq` on `T`. Once `Tir.Mono` binds `T` to a record, the builder's structural comparison `__lyric_eq_P(a, b)` (`build_eqfn.l`, D888) is called instead. No source declares that function, so the AST lowering never emitted it and a caller was "a call of a function the code generator does not know"; every instance of such a generic stayed on the AST copy.

`Lyric.Pipeline.pipeFunctionList` marks these functions `tirOnly` and places them in the instances package. The MSIL bridge now adds each one that is not an instance to `byHome` under the package its key names, so `tirInstancesMsil` emits it in that package's `__TirInstances` class, lowered from its typed body, and its callers link to it as they do to an instance.

## Verification

`scripts/ci/msil-via-tir/eq_helper.l` (`same[P]` over a structural record: the instance and the helper lower from TIR, the generic's own AST copy is the one expected fallback). `structural_equality_self_test.l` loses its `__lyric_eq_P`, `__lyric_eq_Counter` and `__lyric_eq_F` refusals; its `Cell` identity case needs D1442's `==` on a class (#10085).
