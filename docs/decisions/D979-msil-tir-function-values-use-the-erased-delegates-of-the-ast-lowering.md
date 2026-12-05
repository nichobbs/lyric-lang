# D979: Function values are passed, returned and called from TIR with the AST lowering's erased delegates (docs/70 phase 4c, part 4, slice 5a)

**Status:** accepted; implemented. Lambda expressions and closures are the next slice (5b).

## Context

A function-typed value is, on the AST path, the erased delegate of docs/52: `System.Action` for `() -> Unit`, `Action`N<object,...,object>` for a `Unit` result, `Func`N+1<object,...,object>` otherwise, each argument boxed at the call and the result unboxed (or cast). TIR-lowered and AST-lowered functions of one assembly pass function values to each other during the transition (D961), so a delegate shape that differs from the AST encoding for any signature would be a silent cross-path miscompile. A `@externTarget` function's own function-typed parameters are closed delegates (D122); their headers differ from the erased type and fall back through the header check.

## Decision

1. **The type is the AST lowering's.** `msilTyOf(TFunc(params, ret))` is `funcValueTy`: the erased delegate above, for at most six `in` parameters and a result that is not `Never`; an async function type, one with an `out` or `inout` parameter, and a result with no MSIL type are not lowered. A parameter, local, field, result or argument of that type therefore agrees with the AST registry's type, which the existing header and argument checks compare.
2. **A call through a function value** (`Indirect`) lowers the delegate, then each argument boxed as `object` (reference types need nothing), then `callvirt Invoke` through the erased `Func`/`Action` member the AST lowering builds (`buildFuncNInvokeTok`, `buildActionNInvokeTok`, `System.Action::Invoke`), then unboxes (value types) or casts (`String`, classes) the result. A `Unit` function is an `Action` and leaves nothing. A result of any other type falls back.
3. **Not in this slice:** lambda expressions (`XLambda`: the lifted method and its closure class, docs/53, D113), a bare function name used as a value, and the `Action`-or-`Func` test for a value the AST knows only as `object`. A function that writes a lambda stays on the AST path and is counted ("expression XLambda"); so does the AST-synthesised `__lambda_N` ("no TIR body"), which becomes TIR with the builder work (3c part 8).

## Verification

`scripts/ci/msil-via-tir/funcvalues.l` lowers the functions that take, call and return function values (an `Int`, `String`, `Double`, `Bool` and `Unit` signature, an `Action` and a `Func`) while the AST-lowered `main` builds the lambdas, passes them to the TIR-lowered functions and calls the function a TIR-lowered function returns; it runs both ways in `msil-via-tir-e2e.sh`, and ilverify reports no error. `fallbacks.l` no longer falls back on its function-typed parameter.
