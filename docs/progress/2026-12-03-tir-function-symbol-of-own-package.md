# A function takes the symbol of its own package (docs/70 phase 3c, D1036)

Two packages written alike no longer swap the symbols of a same-named function: the Proj7 project of `llvm_self_test_impl_direct.l` lowers every function from TIR on native. Fixture: `scripts/ci/native-via-tir/samenames`.
