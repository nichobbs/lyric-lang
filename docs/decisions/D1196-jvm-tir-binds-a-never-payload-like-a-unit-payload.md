# D1196 - JVM TIR binds a `Never` payload like a `Unit` payload

**Status:** shipped

`Err(e)?` or `None?` used as a statement (or as a tuple element, or bound to `_`) is a match over a `Result[Never, E]` or `Option[Never]`, whose `Ok` or `Some` field has the type `Never`. `Never` is `JVoid` on the JVM, so binding that field to a local made `adaptTo` fail with "a pattern binding of type Unit where V is wanted" (the census group of 14 functions, all in `propagate_ctor_operand_self_test.l` and its relatives). A `Unit` payload already had the right shape: `isUnitBinding` records the local in `LCtx.unitLocals`, no field is read and a read of the local emits nothing (D1193). `Jvm.TirLower.isUnitBinding` now treats a binding of type `Never` the same, because the arm that reads it never runs, and `lowerTuplePattern` skips a tuple element whose pattern is such a binding instead of reading it from the `ArrayList`.

Pinned by `scripts/ci/jvm-via-tir/neverbind.l` in `jvm-via-tir-e2e.sh` (7 of 7 functions lowered from TIR, output identical to the AST path and as specified: the statement, `val _`, tuple-element and `None?` forms taken and not taken). `propagate_ctor_operand_self_test.l` goes from 45 to 50 of 55 functions lowered from TIR (the rest are other groups: `pass[String]` Mono names and `toString of Never`).
