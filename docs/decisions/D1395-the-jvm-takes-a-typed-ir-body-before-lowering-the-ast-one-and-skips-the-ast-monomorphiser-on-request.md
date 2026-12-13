# D1395: the JVM takes a typed IR body before lowering the AST one, and skips the AST monomorphiser on request (docs/70 phase 4b part 20)

**Status:** accepted; implemented. The JVM half of D1382 (MSIL, #10000). Tracked for removal in #10007.

## Problem

The coordinator's check (A) for adopting `pipeSkipsAstMono`: "no AST body may be lowered first and then replaced by its TIR body". The JVM did exactly that. `Jvm.Codegen.lowerPackage` lowered every function from the AST (`lowerFunc`), then `tirOrAstFunc` asked `TirLower.tirTryFunction` for the typed IR's lowering and, when it agreed on the descriptor, kept that and dropped the AST body's closures (`dropReplacedClosures`). A body the AST lowering cannot lower, because the monomorphiser that made the copy of a generic it calls was skipped, failed the package for a function the typed IR was going to replace. Module values were the same (`prelowerModuleVals` lowered every initialiser from the AST).

## Decision

1. **A function the typed IR takes is not lowered from the AST** (`tirFirstFunc`, `06_items.l`): the AST lowering's name and descriptor are derived without the body (`astFuncDescriptor`, which repeats `lowerFuncScoped`'s own derivation), `tirTryFunction` is asked first, and `lowerFunc` runs only for the functions it does not take. The census counts are unchanged (the same function is asked once), `@externTarget` wrappers are noted as before, and `tirOrAstFunc` is gone. A default build is also faster: the 160 fixtures of `scripts/ci/jvm-via-tir/` take 8.4 s per build instead of 10.4 s.
2. **A module value's initialiser is lowered from the typed IR first** (`TirLower.tirModuleValInit`): `moduleValAsFn` lowered as a static method `__val_init_<name>()` of the unit's class (the shape MSIL's D1346 uses), which the class initialiser calls; the value's field type is the method's result type. One that the typed IR does not cover is initialised from the AST as before. A module value's initialiser is not a function of the program, so it is not counted in the census and its fallback is not a strict violation.
3. **`LYRIC_JVM_SKIP_AST_MONO=1` is an interim, opt-in switch** (default off): with it, a strict package's middle end runs with `skipAstMono = pipeSkipsAstMono(label, strict)`. `scripts/ci/jvm-skip-ast-mono-e2e.sh`, run by `compiler-self-tests-batch.sh`, builds every fixture of `scripts/ci/jvm-via-tir/` with the switch and requires the stdout of the build without it; the removal issue #10007 names the condition for making it the default.
4. **Prerequisites of making it the default**, the two fixtures that do not build with the switch (`KNOWN_BLOCKED`): `morelower` (a module value that calls a generic `@externTarget` wrapper, `Std.EnvironmentHost.newConcurrentMap`: the typed IR has no lowering for a call of a generic extern wrapper) and `structtostring_generic` (a call of the structural renderer `__lyric_str_<T>` of a generic type from an instance: a TIR-only function the code generator does not know, D1304 stage 3). Both are in #10007.

## A refusal that went away

`scripts/ci/private-helper-carry-e2e.sh` pinned that the JVM refuses (T0123) a carried generic whose body calls a private helper that reads module state, "until its provider adoption (D1248)". T0123 was raised while lowering the AST copy of the instance; the typed IR's body of the same instance calls the helper through its host class (the helper is a hidden export, D1222) and shares its module state, as dotnet's does (D1208). With the typed IR taken first the AST copy is not lowered and the refusal is gone, so the JVM case now requires what dotnet's requires: the build succeeds and the test passes. The case became stricter (it runs the program), not weaker.

## Verification

All 160 fixtures of `scripts/ci/jvm-via-tir/` build with the switch except those two, and build with the same census as before without it; the stdout of each fixture is that of the AST path's build (only a panic's stack trace lines differ by one, as before).
