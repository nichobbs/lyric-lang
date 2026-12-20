# D995 - The JVM TIR lowering lowers `scope`, `spawn` and `await` of a handle (docs/70 phase 4b, slice 32)

**Status:** accepted and implemented. Builds on D994 (the finalizer stack).

## Decision

1. **`Task[T]` is an `Object`.** The built-in `Task` (symbol id -1, `builtinTaskTypeId`) maps to `Object` in every position, as on the AST path: a `Future` when a `spawn` ran in a `scope`, a plain value otherwise. The typed `Future` is never named in a descriptor.
2. **A `scope` is a virtual-thread executor and a finalizer.** `scope { body }` stores `Executors.newVirtualThreadPerTaskExecutor()` in a temporary, pushes its slot on `LCtx.execs` and opens a D994 region whose finalizer is `ExecutorService.close()` (which waits for the tasks), so the executor closes on the fall-off, on `return`, `break` and `continue`, and on an exception. The `Fin` record carries either a body or an executor slot.
3. **`spawn e` is a `Callable` closure submitted to the innermost executor.** The locals `e` reads are captured by value into a closure class that implements `java.util.concurrent.Callable` (`LClosure` with `ifaceClass` `Callable`, method `call`); the result is boxed (`Unit` is `null`) and `submit` returns the `Future`. A spawn that would capture an `out`, `inout` or by-reference local falls back. A `spawn` with no enclosing scope (reachable only through a lambda, since V0034 rejects it otherwise) runs at once and its boxed value is the handle.
4. **`await` of a `Task` calls the package's `__lyric_await(Object)Object`** (always emitted, it unwraps `ExecutionException` to the cause and passes a non-`Future` through) and unerases the result to the node's type.

## Tests

`scripts/ci/jvm-via-tir/spawns.l`, run both ways by `jvm-via-tir-e2e.sh` with every function lowered from TIR: two spawns joined by an early `return`, a join on the fall-off, a `String` result, a `Unit` task, and a task that panics, observed by a `catch` around the call.
