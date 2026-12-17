# D1484 — A module value initialised from another module value is hoisted into its `__val_init_` method

**Status:** shipped

D1473 moved the `.cctor` initialisers of module values onto the typed IR by hoisting each computed initialiser into `__val_init_<name>()` (D1346). A value initialised from another literal value (`val derivedLit: Int = literalInt`, `val modL: Long = modI`) counted as folding into one `ldc` and was lowered by the AST lowering, which strict mode refuses ("a module-level initialiser lowered by the AST lowering").

**Decision.** Only a literal of its own folds into one `ldc`. A value whose initialiser is a path to another module value, with or without a widening, is hoisted like any computed one, so the typed IR lowers it and the `.cctor` holds a call. Its readers load the field instead of inlining the value.

**Tests.** `msil-via-tir/module_val_derived.l` (a copy, a widening and a `Bool` copy; AST and typed-IR outputs identical) in `msil-via-tir-e2e.sh`; `module_val_self_test.l` and `unsigned_widen_self_test.l` build in strict project mode.
