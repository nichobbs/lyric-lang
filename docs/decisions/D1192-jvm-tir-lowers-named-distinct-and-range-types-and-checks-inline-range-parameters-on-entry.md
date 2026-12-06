# D1192 - JVM TIR lowers named distinct and range types and checks inline range parameters on entry

**Status:** shipped

A named distinct or range type (`type Age = Int range 0 ..= 150`, `type Cents = Long`, `type Rate = Double range 0 ..= 1`) is a wrapper class on the JVM, emitted by `Jvm.Lowering.lowerDistinctType` with a private `$value` field behind a `$value()` accessor and the static `from` and `tryFrom` that check the range. `Jvm.TirLower` now gives such a type that class as its JVM type (`distinctRepOf`: the builder records a distinct type's underlying type on its `TSymEntry`, which no other type has), lowers `CvWrapDistinct` as the static `from` (so the range check and its panic message are the class's, as on the AST path), `CvUnwrapDistinct` as `$value()`, `IoTryFrom` as the static `tryFrom`, and `toString` of a distinct value as the underlying value's rendering. Range checks on `Double`-backed types need no lowering of their own: they live in the class.

Arithmetic on an inline range type (`Int range 1 ..= 5`) still falls back ("an operator on Int range ..."): the TIR does not yet carry the range checks of a `var` assignment or of an argument through a function value (`range_refinement_self_test.l` on the JVM caught it when the operator was lowered), so the AST path stays the authority until the builder emits them.

A function whose `in` parameter has an inline range type no longer falls back to the AST path: the TIR lowering checks the parameter on entry (`emitRangeGuard`, the same guard `CvRangeCheck` uses), worded `RangeViolated: Pkg.f parameter x must be in Int range 1 ..= 5` as the AST elaborator words it, so a caller that stays on the AST path still relies on the callee's check. The caller's own `CvRangeCheck` runs first from TIR callers; its message names the checker's subject, not the callee's parameter (a difference in wording on a panic, not in whether it panics). An inline range parameter over a type other than `Int` or `Long` still falls back.

Pinned by `scripts/ci/jvm-via-tir/distinct.l` (8 of 8 functions from TIR, output identical to the AST path) in `jvm-via-tir-e2e.sh`.
