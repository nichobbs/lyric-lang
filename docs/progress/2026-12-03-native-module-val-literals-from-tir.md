# Native: literal module-level values inline from their typed TIR initialiser (D1076)

Docs/70 phase 4a, step 2 of deleting the AST path. `LlvmTir.lowerConstInit` lowers a literal value's typed initialiser to a constant, `resolveTirGlobal` prefers it over the AST literal, and the instances unit carries every package's values (`sharedVals`). Inert until the builder fills `TPackage.vals`; the fallback is the AST literal.
