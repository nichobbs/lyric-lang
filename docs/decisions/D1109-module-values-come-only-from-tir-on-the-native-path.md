# D1109: module-level values lower only from TIR on the native TIR path

Status: accepted (docs/70 phase 4a, #8613; step 3 of deleting the AST path; completes D1076).

## Decision

`resolveTirGlobal` no longer falls back to the AST literal (`plainStringLiteral`, `foldedNegativeLiteral`, `lowerModuleVal`) for a literal-initialised module value. A literal value is the constant `LlvmTir.lowerConstInit` makes of its typed initialiser (D1076), or the function that reads it stays on the AST path with a census line `no module-level value for symbol ... (check 6)`. `foldedNegativeLiteral` and `plainStringLiteral` are deleted. The census over `scripts/ci/native-via-tir/modulevals.l` and the native sweep had no `takes the AST literal` line since 3c folded negated literals.

## Consequences

`lowerModuleVal` is reached only from the AST expression lowerer, so it goes with the AST path.
