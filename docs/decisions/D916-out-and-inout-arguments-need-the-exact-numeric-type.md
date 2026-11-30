# D916 - An `out` or `inout` argument has the parameter's exact numeric type

**Status:** accepted, implemented in `Lyric.TypeChecker` (docs/70 phase 3c; #9530, found by phase 4a part 13's native `inout` suite migration)

## Decision

1. **A width conversion cannot apply to a place the callee writes through.** `argSatisfiesParam` widens numeric types for every parameter mode, so `bump(n)` with `n: Int` and `bump(x: inout Long)` type-checked, and the callee would write a `Long` through an `Int` slot. A call whose `out` or `inout` parameter and argument are both numeric primitives that differ is now **T0043**, with a note that an `out`/`inout` argument must have the parameter's exact type. `in` parameters still widen; an `extern` function keeps its own rule (`argSatisfiesExternParam`).
2. **Before:** the build stopped in the TIR builder with I0003 ("call-arg-type: argument 0: expected Long but found Int", an internal compiler error) on dotnet, the JVM and native, and the old native AST path reported "must match the parameter's declared type exactly" at codegen (#6813). An ordinary user mistake is now a located diagnostic on every target.
3. **Scope:** only numeric width differences. Other by-reference mismatches (a record, an interface, a range subtype) are not changed here.

## Tests

`testdata/reject/inout_arg_needs_widening` and `out_arg_needs_widening` (T0043, both targets of `lyric check`); `typechecker_self_test.l` pins the accepted exact-type forms and that an `in` parameter still widens.
