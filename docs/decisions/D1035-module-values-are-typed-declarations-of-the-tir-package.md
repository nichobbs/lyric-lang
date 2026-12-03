# D1035 - Module-level values are typed declarations of the TIR package

**Status:** data model shipped; builder, verifier and passes follow in this decision's later slices

A module-level `val` or `const` existed in the TIR only as `XGlobal(sym)` reads: its initialiser stayed in the AST, so native lowered the literal ones through the AST `lowerModuleVal` and the rest as synthesised AST functions, which keeps the AST expression lowerer alive and blocks deleting the native AST path (4a part 19's call-graph, #8613).

`TPackage.vals: List[TModuleVal]` (default empty) carries each value: its symbol (DefPath `Pkg::name`, the one a read names), name, type, `isConst`, `isPub`, the typed initialiser and the span. Values are listed in declaration order, initialised after the packages the package imports, and an initialiser may read an earlier value of its package. A destructuring `val` is not listed and is counted as uncovered. The field defaults to empty, so JVM, MSIL and every pass that does not read it are unaffected; a pass that rebuilds a package must keep it (the next slice).
