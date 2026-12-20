# D1090: the MSIL TIR lowering lowers `spawn`, `await` of a handle and the blocking `await` of a plain function (docs/70 phase 4c part 5)

Status: accepted; shipped.

## Decision

1. **`Task[T]` has an MSIL type.** The checker's built-in `Task[T]` (the built-in type with id -1, D166) is the CLR `Task<T>` (`Task` for `Unit`), through `TirLowerEnv.tasks` (`TirTaskEnv`, filled by the code generator with its own task helpers), so locals, parameters and `var` handles of that type lower and are saved across suspensions like any other local.
2. **`spawn e`** lowers the call `e`, which starts its task and leaves the `Task` on the stack: that is the handle, as on the AST path (MSIL's `scope` has no join of its own, D119 slice S6 is not shipped). A callee the code generator resolved synchronously (a blocking `@externTarget async`) is wrapped as a completed task, as `wrapResolvedAsTaskMsil` does.
3. **`await` of a handle.** An `await` whose operand is not a call but a value of type `Task[T]` (a handle local, a field, any expression) lowers the operand and goes through the same awaiter protocol as an awaited call, a suspension in an async function.
4. **Blocking `await`.** Outside a state machine (a plain function, a test body, `main`) `await e` is `GetAwaiter`, store the awaiter in a local, `GetResult` on its address, as `emitBlockingAwait` does. A callee that returns a value (not a `Task`) passes through.
5. **Still on the AST path:** `scope` with a handle binding (the TIR builder does not build it, "a scope with a handle binding": 3c part 8) and async generators.

## Verification

`scripts/ci/msil-via-tir/spawns.l`: two spawns joined by an early `return`, fall-off, a reference-typed result, a `Unit` task, a reassigned `var` handle, blocking awaits and `spawn` in a plain function, and `main` awaiting; 12 of 12 functions lowered, identical to the AST build, ilverify-clean. `async_spawn_self_test`, `async_sm_self_test` and `defer_self_test` give the same pass counts with the switch on and off.
