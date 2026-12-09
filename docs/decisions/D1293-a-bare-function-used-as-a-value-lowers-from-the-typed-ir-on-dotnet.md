# D1293: a bare function used as a value lowers from the typed IR on dotnet as a forwarding closure (docs/70 phase 4c part 15)

**Status:** accepted; implemented. Thirteen functions of the compiler's self-tests (and `lowerFormatBuiltin`) stayed on the AST path with `a module value the code generator does not know: <function>`.

## Decision

`apply(double, 5)` and `val f: (Int) -> Int = double` read the function as a module value (`XGlobal` of the function's symbol with a function type). The AST lowering synthesises a forwarding thunk item per referenced function (`synthesizeBareFuncRefThunksMsil`, #5362) because a function's own method has a genuine signature, not the erased `Func<object, ..., object>` ABI a function value has. The typed IR has no AST to add the item to, so `Msil.TirLower.lowerFuncRef` makes the equivalent closure with the lambda machinery of D1104: it builds the lambda `{ p0, p1 -> f(p0, p1) }` as a typed IR node (parameters from the function type, one `TArgIn` argument each, the call of the function as the body) and lowers that. The result is called like any function value, from either lowering.

The function must be one the unit can call (a function of the build, a restored or standard library one) and take only `in` parameters; an `async` function value, an `out` or `inout` parameter, and a generic function stay on the AST path with their own reason.

## Verification

`scripts/ci/msil-via-tir/funcrefs.l` (12 of 12 functions from TIR, identical output on both builds): a function passed as an argument, bound to a `val`, taking two parameters, over strings and a `Unit` function.
