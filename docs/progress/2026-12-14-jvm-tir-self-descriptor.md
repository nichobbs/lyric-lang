# 2026-12-14: JVM TIR gives an `impl` method the AST lowering's erased `Self` descriptor (D1221)

docs/70 phase 4b, part 11, slice 8 (census group "its descriptor differs from the AST lowering's").

- `Jvm.TirLower.lowerTirFunctionWith` declares a `Self` parameter or result as the AST lowering's `Object` and narrows the parameter on entry; the fallback reason prints both descriptors, and `jvm-fallback-census.sh` folds them into one family.
- Fixture `scripts/ci/jvm-via-tir/selfimpl.l`: 3 of 3 functions lowered from TIR. Before: the impl methods of `self_join_self_test.l` (1), `impl_generic_target_self_test.l` (6) and `erased_receiver_narrowing_self_test.l` (1) were the fallback; after, none of them is this reason (the rest of those files show other groups: "no TIR body", a for loop pattern). The census listed the group as 23 in the three artifacts of main's run 47751410956; the after-count comes from this PR's CI.
- Found on the way, for the builder session: a `where T: Pick` generic that calls a `Self`-typed interface method fails with `I0003 ... interface method #N is not defined by any loaded package` (repro in the PR description).
