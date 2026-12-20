# D1410: a JVM async function value is an ordinary function value, because an `async func` is a synchronous method (#10034)

**Status:** accepted; implemented for `--target jvm`. The JVM counterpart of D1402 and D1409.

## Decision

`val g = fetchOne; await g()` failed on the JVM: the typed-IR lowering refused an async function type (`jvmTyOf`), a reference to an async function (`lowerFnRef`) and a call through an async function value (`lowerIndirectCall`), so the function fell back to the AST code generator, which fails with J008 ("reference 'fetchOne' resolves to no local ...").

An `async func` is a synchronous method on the JVM (docs/44, D942: no suspend point), so its call already leaves the result and `await` of it is that value. Its function value is therefore the closure a synchronous function gets: the three refusals are removed, the closure's `invoke` calls the method and returns the boxed result, and the await of a call through the value is `lowerAwait`'s existing pass-through of a non-task operand. An async lambda written in the source stays refused ("an async lambda").

## Verification

`scripts/ci/jvm-via-tir/async_func_values.l` (non-generic, parameters, `Unit` result, implicit await, generic instance) is built from TIR only (the AST build fails) by `check_tir_only` in `jvm-via-tir-e2e.sh`, which asserts the census and the output.
