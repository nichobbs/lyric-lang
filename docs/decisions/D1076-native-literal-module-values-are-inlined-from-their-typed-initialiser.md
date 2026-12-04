# D1076: native literal module-level values are inlined from their typed TIR initialiser

Status: accepted (docs/70 phase 4a, #8613; step 2 of deleting the AST path; follows D1035 and D1075).

## Decision

A call graph of `llvm_codegen.l` showed that the AST expression lowerer survives the removal of `lowerFunction` through one path: `resolveTirGlobal` -> `lowerModuleVal`. A module-level `val` with a non-literal initialiser is already hoisted before the TIR build into `__lyric_mvinit_<name>()`, an ordinary zero-argument function that lowers from TIR, with its lazy `mvensure` initialisation and start-up ordering in the code generator's module emission (unchanged). Only a literal-initialised value (`isLiteralInit`: a literal, parentheses, a negated literal), inlined at each use at its declared width, went through the AST lowerer.

With `TPackage.vals` (D1035, the typed initialiser of every module-level value), `resolveTirGlobal` now looks the symbol up in the bundle's values (`TirUnitMaps.modVals`: the unit's own and, from the instances unit's `sharedVals`, every other package's) and lowers a literal value's `init` through `LlvmTir.lowerConstInit`: a `String` is its text (the global is made at each read), anything else must lower to a constant with no instruction, global, local or problem, and at the type the value is declared at. A value the builder has not listed, or whose initialiser is not a plain constant (an expression the builder did not fold), takes the AST literal as before, so the change is inert until the builder fills `vals` and never refuses a program the AST path compiled.

## Consequences

When the builder lists every literal value and the census over the native sweep is zero, `lowerModuleVal`, `foldedNegativeLiteral` and `plainStringLiteral`'s callers leave the TIR path, and with `lowerFunction` and `lowerFunctionEnv` the AST expression lowerer (about 336 functions, half of `llvm_codegen.l`) is unreachable and can be deleted. `scripts/ci/native-via-tir/modulevals.l` (literals of every width and kind, a value reading another, one calling a function) guards the behaviour on both paths.
