# D1454 - MSIL lowers a `return` of a `Never` value and reads an `Int`-literal module value at its `Long` type from the typed IR (docs/70 phase 4c part 27)

**Status:** accepted; implemented. Extends D1403 (the strict census); the `Never` return matches the JVM's D1340.

## Context

Two more refusals of the strict census. `return match n { ... every arm returns ... }`, the body `@derive(Hash)` writes for a union, has type `Never`, and `requireSameTy` refused it against the function's `Int` (`Shape.hash` in `map_key_self_test`). And a module value annotated `Long` whose initialiser is an integer literal (`val (a, b): (Int, Long) = (1, 2)`, `val modL: Long = 7` after destructuring) is registered by the AST lowering as an inlined constant at the literal's `Int` type, so the typed IR saw a type that was not the checker's; the AST path then adds an `int32` to an `int64` (it printed 3 for `b + 3000000000`).

## Decision

- A `return` whose value has type `Never` lowers the value and ends the path (`ldnull; throw` when the value left the path live), with no return instruction and no type comparison.
- A read of an inlined module constant registered at `Int` where the checker's type is `Long` pushes the value with `ldc.i8`. The checker's type is the value's; a non-inlined value with a different registered type stays refused. The AST registration is not changed (it is being deleted); the wrong AST result is recorded in the fixture's header.
- A refusal that compares two types names both (`a return value whose type X is not the destination's Y`, `a module value whose type X is not the registered Y`).

## Verification

`scripts/ci/msil-via-tir/never_return.l` (3 of 3 from TIR, output identical to the AST build) and `module_val_long.l` (strict only, `3000000002`). Under `LYRIC_MSIL_TIR_STRICT=1`, `map_key`, `module_val_destructure` and `unsigned_widen` self-tests build and pass.
