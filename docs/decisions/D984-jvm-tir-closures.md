# D984: lambdas and calls through function values are lowered from TIR on the JVM (docs/70 phase 4b, slice 21)

Status: accepted; shipped. Slice 21 of the plan of D930.

## Decision

A function value has the code generator's own ABI: an object implementing `Lyric/Lyric$Lambda`, whose `invoke(Object[])Object` takes the arguments boxed in an array and returns an `Object`. Descriptors erase a function type to `Object`, so `jvmTyOf` does the same and the interface is checked (`checkcast`) where a value is called.

- **A call through a function value** (`Callee.Indirect`) boxes each argument into an `Object[]`, calls `invoke`, and unboxes the result (`emitUnerase`); a `Unit` result is dropped. `out`/`inout` arguments and `async` function values fall back.
- **A lambda** (`XLambda`) is lowered into a class `<package>$TirLam$<n>` handed to the package through `TirLowerEnv.emitted` (D983). The body is lowered by a nested lowering context (`LCtx` with `lambdaRet`): the prologue unpacks the parameters from the array (`CvUnerase` semantics: unbox or cast) and reads the captures from the closure's fields; a `return` and the tail box the value (`emitResult`) and a `Unit` returns `null`.
- **Captures** follow the TIR's `Capture.mode`: by value is a copy of the local's current value (a field of the local's type); by reference (`CmByRef`) is the local's heap cell, the mechanism of D983, shared with the enclosing function, so the closure and the function see one variable. The pre-pass `byRefLocalsOf` now also marks the locals a lambda captures by reference. A captured `out`/`inout` parameter falls back.

A function reference used as a value (a named function), a lambda that is `async`, and a lambda parameter or capture of a type the lowering does not cover still fall back.

## Verification

`scripts/ci/jvm-via-tir/closures.l`: a lambda passed to a higher-order function, two parameters, capture by value, capture by reference (a counter), a string capture, and a lambda nested in a lambda; 9 of 9 functions lower and the output is the AST path's. The JVM self-test sweep gives identical pass counts with the switch on and off.
