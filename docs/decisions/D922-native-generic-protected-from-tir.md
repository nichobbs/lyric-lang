# D922: generic protected types on native: the TIR design (not implemented)

Status: accepted as a design; implementation is staged and tracked (see "Tracking"). Nothing in the compiler changes with this entry.

## Findings

1. **What works today.** D176 lowers a generic protected type through the generic-record and generic-function machinery of the AST path: a layout per instantiation (the user fields, the trailing `__mutex`, `synthProtectedDtor`), and per member a generic `<Type>.<m>.__inner` (the desugared body) and a generic `<Type>.<m>` wrapper (lock, call, unlock), both instantiated at the first use by `ensureFnInst` (`<pkg>.<Type>.<m>[.__inner].<arity><<args>>`).
2. **Why the TIR path cannot just join in.** `tirTry` runs only for the non-generic functions of a unit (`u.fns`); every instance of a generic is lowered by `ensureFnInst` through `lowerFunctionEnv`, the AST lowering, triggered by an AST call site. A TIR caller (`s.hit(5)` on a `Store[Int]`, a monomorphised member `Pkg::Store::hit[Int](Int)`) has no IR name for the callee and nothing that creates the instance, so the caller falls back (strict mode reports `a local of type ...Store[Int]` and `a call with no IR name`). Registering the instance layout alone (tried in part 16) only moves the fallback to the member calls.
3. **The census.** The strict fallback report is `none` for every native-platform script of the last green run (text, gpu, draw, window, gpu-window, game, ui-native, parallel, access-platform on linux-arm64 and macos). Generic protected types are the one known fallback left (`protected_byref_self_test.l`).

## Design

Three pieces, each independently testable, in this order:

1. **Layout.** `registerTirInstances` registers a protected generic-record instance in `protRecs` (it has the layout the lowering needs: fields, the lock as the last field) as well as `known`, so locals and constructions of `Store[Int]` lower from TIR.
2. **Names and bodies.** For a monomorphised member of a generic protected type (`Pkg::Type::member[Args](...)`, with `Type` in `protectedRecNames` under its own key), the lowering gives the member symbol the wrapper's IR name `instIrName("<pkg>.<Type>.<m>.<arity>", argTys)` and lowers the TIR body as the instance's `<pkg>.<Type>.<m>.__inner.<arity><<args>>` (the body without the lock, as for a non-generic protected member, `tirTry`'s `__inner` case), through the same `lowerWithTuples` the interface-vtable instances use. `Store::hit[Int]` entries are found by symbol, not by AST name matching.
3. **The wrapper and the trigger.** The lock wrapper of an instance is an `NFunc` built by `registerProtectedMethods` for non-generic types; it takes the instance's `NRecInfo` (its mutex field index), which `instantiateGenericRecordOpt` already registers. A TIR call to a member of an instance that is not yet emitted records it in `needFns` (the existing mechanism of `instantiateTirOnlyFn`), and the consumer emits the wrapper and the TIR-lowered inner function once per instance.

When piece 3 lands, `ensureFnInst`'s generic protected path (and `collectGenericProtectedMethods`) is dead code with the rest of the AST function lowering.

## Tracking

#9635 (issue) carries the plan and the acceptance test: `protected_byref_self_test.l` and `llvm_self_test_n34.l` with `LYRIC_NATIVE_VIA_TIR=1` report no fallback, and `generic_protected_self_test.l` passes on native.
