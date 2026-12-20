# 2026-12-04: MSIL TIR lowers try and defer in async functions, and a defer block that awaits (D1088, D1089)

docs/70 phase 4c part 5. The MoveNext body lowered from TIR (D1087) now covers `try`/`catch`/`finally` and `defer` in async functions: resuming at an await after a `defer` re-enters the protected region through its own dispatch, and the `finally` runs once, when the function finishes. A `defer` block that awaits (#9502) is lowered with a pending exception: the region catches, the deferred block runs outside it, then the exception, `return`, `break` or `continue` continues. The AST lowering refuses that program with a precise T0120 instead of emitting invalid IL. Fixtures `asyncs_region.l` and `asyncs_defer_await.l` in `scripts/ci/msil-via-tir/`.

The same part lowers `spawn`, `await` of a spawned handle and the blocking `await` of a plain function (D1090, `spawns.l`): `Task[T]` is the CLR `Task<T>`, `spawn` is the call's task, a plain function blocks in `GetResult`. `scripts/ci/msil-via-tir-e2e.sh` now requires `asyncs`, `asyncs_region`, `asyncs_defer_await` and `spawns` to lower every function from TIR.

Async generators follow (D1091, `generators.l`): `yield`, dispose mode and region dispatch lowered from TIR into the generator class's MoveNext; the consumer's `for` over a generator stays on the AST path.
