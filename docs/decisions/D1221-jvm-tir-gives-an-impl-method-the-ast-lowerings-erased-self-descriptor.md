# D1221 - JVM TIR gives an `impl` method the AST lowering's erased `Self` descriptor, and the census says why a descriptor differs

**Status:** shipped

An `impl Pick for Acc { func pk(self: in Self, other: in Self, c: in Bool): Self }` implements an interface method whose JVM signature has `Self` erased to `Object`: the AST lowering declares the method `(Object, Z)Object` (narrowing `other` to `Acc` on entry), so it overrides the interface method. The TIR lowering declared `(Acc, Z)Acc`, which overrides nothing, so `tirTryMethod` compared the two descriptors and kept the method on the AST path ("its descriptor differs from the AST lowering's", 23 functions in the corpus census). `Jvm.TirLower.lowerTirFunctionWith` (`lowerTirFunctionAs` is its wrapper without an AST descriptor) now takes the AST lowering's non-receiver parameters and result: a parameter the AST erased to `Object` where the TIR has a class is declared `Object` and narrowed once on entry (`checkcast`, then a slot of the class, which every read of the parameter uses), and a class result the AST erased to `Object` is declared `Object` (the body still returns the class; `areturn` accepts it). The check that the two descriptors now agree stays, so any other representation difference is still a fallback.

Because the reason said nothing about the cause, the fallback now prints both descriptors ("its descriptor differs from the AST lowering's (TIR (...)V, AST (...)V)"), and `jvm-fallback-census.sh` folds them into one family.

Left on the AST path: a result the TIR declares `Object` where the AST has a class (the value-generic `Ring__V3` of `value_generic_protected_self_test.l`), which needs the `V<n>` class naming of D1199 applied to protected types.

Pinned by `scripts/ci/jvm-via-tir/selfimpl.l` in `jvm-via-tir-e2e.sh` (3 of 3 functions lowered from TIR, output identical to the AST path: two impls whose `Self` parameter and result are erased). `self_join_self_test.l` goes to 3 of 4 and `erased_receiver_narrowing_self_test.l` to 10 of 11 functions lowered from TIR.
