# D1036 - A function takes the symbol of its own package

**Status:** shipped

`symTableFuncSymOf` found a function's symbol among the table's functions of the same name by the declaration's position in its file. A package built after another has that package's items in its table, so two packages written alike (a function of the same name at the same offset, as in a project that copies one package into another) gave the later package's function the earlier one's symbol: the two `run` functions of `llvm_self_test_impl_direct.l`'s Proj7 project were swapped between their units, and native kept both on the AST path ("no TIR body"), found by 4a part 19.

`symTableFuncSymOfIn(tbl, pkg, fn)` takes the symbol of a function of `pkg`; the builder passes the package being built (`TyConvCtx.curPkg`, set by `buildPackage`), and the `Std.String` helper lookups pass `Std.String`. A table with no function of that package gives `symTableFuncSymOf`'s answer, as before. Pinned by `tir_mono_self_test.l` (a function of a package carries a symbol of that package) and the `samenames` project in `native-via-tir-e2e.sh`.
