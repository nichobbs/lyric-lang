# D1354: the MSIL TIR lowering builds a lambda for a host delegate as that delegate and types a `ValueTask` (docs/70 phase 4c part 18)

**Status:** accepted; implemented. Extends D1163, D1164, D1343 and docs/50 (D122).

## Problem

A lambda passed to an `@externTarget` function whose parameter is a typed host delegate (`SocketsHttpHandler.ConnectCallback`, `HttpClientHandler.ServerCertificateCustomValidationCallback`, a `ThreadStart`, a `MatchEvaluator`) was lowered as the erased `Func<object, ...>` of docs/52. The extern stub's parameter is the closed delegate the member's metadata names (D1164), so the argument did not match: `Std.HttpHost`'s `newUnixSocketHandler` and `applyTlsOptions` stayed on the AST path (`an argument whose type GN... is not the parameter's`, `a lambda of type func(extern ...)`). A `ValueTask<T>` of a host class had no MSIL type (D1343 gave only the extern stub's result one), so the lambda for the connect callback, whose result is one, could not be typed either.

## Decision

- A lambda that is the argument of a call whose parameter is a typed delegate (a closed `System.Func`/`System.Action` or a named delegate) is built as that delegate: the `Invoke` of its closure class has the lambda's own parameter and result types (no boxing on the way in or out), a closed `Func`/`Action` is checked against the lambda's types, and the delegate is constructed with the `.ctor(object, native int)` of the closed or named type (`TirLowerEnv.delegateCtor`, from the code generator's `buildFuncNTypedCtorTok`, `buildActionNTypedCtorTok` and `buildNamedDelegateCtorTok`, as the AST lowering builds it). Any other lambda keeps the erased delegate, so a function value made on either path is called by the other.
- `ValueTask<T>` of a host class is the closed value type `valueTaskTypeOfFqnMsil` gives (`hostTypeMsil` resolves the bracket-suffixed name), so a lambda or a stub call can return it.

## Verification

`scripts/ci/msil-via-tir/externdelegates.l` (9 of 9 from TIR; before, the lambda arguments stayed on the AST path): a `Func<Task>` for `Task.Run`, a named `MatchEvaluator` over a host `Match`, a `ThreadStart`. `scripts/ci/msil-via-tir/host_delegate_valuetask.l` (6 of 6): the connect callback of `SocketsHttpHandler` returning a `ValueTask<Stream>`. The census of the standard library bundle loses `newUnixSocketHandler` and `applyTlsOptions`.
