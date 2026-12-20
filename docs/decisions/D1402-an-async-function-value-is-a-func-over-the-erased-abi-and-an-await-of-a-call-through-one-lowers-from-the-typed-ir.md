# D1402: an async function value is a `Func` over the erased ABI and an await of a call through one lowers from the typed IR (docs/70 phase 4c part 22, #10031)

**Status:** accepted; implemented for `--target dotnet`. JVM and native are open (below). Resolves the gap D1394 pinned with `async_instance_refused`.

## Decision

`val g = fetchOne; await g()` in an `async` function failed on the AST path (T0115) and was refused by the typed-IR lowering (I0004, "a local of type func(): Int"): `funcValueTy` had no type for an async function value, and `lowerAwaitOperand` refused a call of a function value.

- The type of an async function value is the erased `Func`N+1<object,...>` of docs/52 whatever its result (never `Action`, even for `Unit`): its delegate returns the callee's `Task<T>` (`Task` for `Unit`) as `object`.
- A reference to an async function (`lowerFuncRef`) is the forwarding closure of the sync case, whose body is the call typed as the built-in `Task[ret]`, so the closure returns the task unawaited.
- A call through an async function value is lowered only as an await's operand: `Func.Invoke`, then the `object` narrowed to `Task<T>`. A checker-inserted implicit await (`val t = g()`) is an `XAwait` and takes the same path. A call that is not awaited is refused ("a call of an async function value that is not awaited"); an async lambda written in the source stays refused ("an async lambda"). The same code serves non-generic functions and the instances of D1391.

## Refusal coverage

No async shape is refused any more: the checker rejects the remaining spellings (T0225 for `spawn g()`, no async function type syntax, no out/inout in an async function). The census fallback path stays covered by the existing `check_fallbacks` fixtures (`fallbacks`, `generic_unsigned`, `generic_copy`: `no TIR body`, `an equality of arrays of`), which exercise the same reporting. `async_instance_refused` is replaced by the runtime fixture `async_func_values` (non-generic, parameters, `Unit` result, implicit await, generic instance; strict build, run, output asserted).

## Other backends

The same program fails on the JVM (J008, the codegen cannot resolve `fetchOne` as a value) and native (N0007, "a local of type async func(): Int"). Both are separate pieces of work tracked in their own issues, referenced from the PR.
