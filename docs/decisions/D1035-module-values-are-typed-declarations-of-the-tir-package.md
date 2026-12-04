# D1035 - Module-level values are typed declarations of the TIR package

**Status:** shipped

A module-level `val` existed in the TIR only as `XGlobal(sym)` reads: its initialiser stayed in the AST, so native lowered the literal ones through the AST `lowerModuleVal` and the rest as synthesised AST functions, which keeps the AST expression lowerer alive and blocks deleting the native AST path (4a part 19's call-graph, #8613).

`TPackage.vals: List[TModuleVal]` (default empty) carries each value: its symbol (DefPath `Pkg::name`, the one a read names), name, type, `isConst`, `isPub`, the typed initialiser and the span. Values are listed in declaration order, initialised after the packages the package imports, and an initialiser may read an earlier value of its package.

- **Builder** (`buildModuleVals`, build_pkg.l): each single-name `val` (and `const`, which the AST has but the parser does not yet produce) is built where no function is, with the declared type settling an open initialiser and converting the value to it (`buildInitAt`, the same step a local `val` takes). A binding that is not one name (a destructuring `val`) or an initialiser that does not build is left out and counted as uncovered (never an I0002, so a program that built before still builds; the backend keeps lowering that value from the AST). The value's symbol entry says `TSkVal` or `TSkConst`.
- **Passes**: propagate, loops, await hoisting, the unsigned conversions, erasure, contract elaboration and `Tir.Mono` rewrite an initialiser as the body of a function with no parameters (`moduleValAsFn`, `mapModuleVals`), so each pass keeps one rule for expressions; the JVM bundle merge keeps the values.
- **Verifier**: each value has a symbol entry and its initialiser verifies as a function body returning the value's type.

Pinned by `tir_build_self_test.l`, `tir_verify_self_test.l` and `tir_mono_self_test.l`. The native lowering of the initialisers (4a part 19) reads `TPackage.vals`.
