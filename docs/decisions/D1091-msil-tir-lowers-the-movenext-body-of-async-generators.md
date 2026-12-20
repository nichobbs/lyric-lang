# D1091: the MSIL TIR lowering lowers the MoveNext body of an async generator (docs/70 phase 4c part 5)

Status: accepted; shipped.

## Decision

1. **The code generator keeps the class.** `synthesizeGeneratorMsil` still builds the generator class (the `IAsyncEnumerable`, `IAsyncEnumerator` and `IAsyncDisposable` members, the kickoff, the completion epilogue and catch handler) and the hoisting of locals into fields around each yield. Only the body between the state switch and the epilogue comes from TIR, through `Msil.TirLower.tirTryGenerator` (`TirAsyncEnv.gen` set), behind the same `--via-tir` switch.
2. **`yield e`** (`lowerYield`) is the AST lowering's lazy protocol: store the boxed value in `__current`, record the state, complete the consumer's `MoveNextAsync` task with `true` (`TirGenEnv.completeYield`), `leave` MoveNext; the resume label is a target of the state switch; on resume the state is reset to -1 and a set `_disposeMode` leaves to the completion epilogue so every enclosing `finally` runs once (a handler body cannot yield, T0142).
3. **Protected regions** reuse D1088: `closeRegion` and the `finally` state guard are the same code, with the generator's `_state` field.
4. **Awaits block**, as in the AST lowering (a generator suspends only at a `yield`): `lowerAwait` takes the blocking path (D1090) in a generator, and a `defer` block that awaits needs no pending region there.
5. **Locals** are not saved by the lowering: the code generator's post-pass hoists every local that is not a parameter and saves and reloads it at each yield leave and resume label, whoever lowered the body. The parameters are reloaded by the preamble before the try.
6. **Field budget.** The class needs four fixed fields, one per parameter, one per hoisted local and one for the exception; the TIR body is taken only when that fits Pass 1's prediction (`genFieldCountPredictions`), otherwise the generator keeps the AST lowering and is counted (`more generator fields than Pass 1 predicted`).
7. **Still on the AST path:** the consumer's `for` over a generator (`a for loop over Int`, the builder).

## Verification

`scripts/ci/msil-via-tir/generators.l`: yields in straight-line code, `while`, `for` with a branch, strings, `try`/`finally`, after a `defer`, a `break` out of an endless loop and a blocking await; consumers that run to the end and that `break` early (the `finally` and the `defer` run once on dispose); identical to the AST build and ilverify-clean. The generator self-tests (`async_generator`, `generator_dispose`, `generator_control_flow_dotnet`, `generator_for_loop`, `generator_element_type`, `generator_closure_var_capture`, `generator_callee_resolution`) pass the same counts with the switch on and off.
