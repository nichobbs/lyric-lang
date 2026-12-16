# D1474: MSIL re-wraps a function value passed for a host delegate parameter, and F0026 is retired

**Status:** accepted; implemented. Brings MSIL to the JVM's behaviour (D1126) and follows D1473.

## Context

A function-typed `@externTarget` parameter binds to the closed `Action`/`Func` or the named delegate the host member's metadata declares (D122, D1163). A lambda literal passed for it is built as that delegate (D1353). Any other function value (a `val` holding a lambda, a function reference, a call's result) is the erased `Func`/`Action` of docs/52, which is not the host's type. The AST lowering refused that call with **F0026**, but only for generic delegate shapes: for `Thread(ThreadStart)` it compiled the call and the program faulted at run time with an `InvalidCastException` (`Action` to `ParameterizedThreadStart`), a miscompile. The typed IR lowering refused it with a generic fallback reason.

## Decision

- `Msil.TirLower.lowerKnownCall` re-wraps such a value (`lowerAdaptedDelegateArg`): the value is evaluated once, where the argument is, and held in a local; the argument is the lambda `{ p0, p1 -> f(p0, p1) }` built as the host's delegate by the existing typed-delegate lowering (`lowerLambdaAs` with the delegate). The `Invoke` of the closure has the parameter and result types of the function's own, so the host calls a delegate of its own type; the erased call and the unboxing happen inside the closure. A delegate whose types differ from the function's is refused by that lowering with both type lists named (a fallback, so an I0004 under strict mode).
- **F0026 is retired.** Its AST-lowering emission stands only when the typed IR does not take the function (`dropAstDiagnosticsOfTirBodyMsil` drops it when it does, in every package, not only one that skips AST mono). The AST emission goes with the AST lowering.
- `msil-via-tir/delegate_adapt.l` runs `Thread(ThreadStart)` and `Regex.Replace(MatchEvaluator)` with a `val`-bound function value and with a function reference, and `Parallel.For(Action<int>)` with a value-type parameter. `msil_codegen_diag_self_test.l`'s F0026 test now asserts the program compiles.

## Not covered

A delegate with a value-type result is not exercised end to end: the probe with `List<int>.FindIndex(Predicate<int>)` meets an unrelated `BadImageFormatException` in the extern constructor of a closed generic host type (`List`1[System.Int32]`), which is not part of this change.
