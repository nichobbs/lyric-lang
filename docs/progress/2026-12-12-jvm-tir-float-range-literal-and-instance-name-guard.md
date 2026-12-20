# JVM on TIR: a float literal argument to a `Float range` parameter, a guard on instance method name clashes (docs/70 phase 4b part 20, D1386)

`probability(0.75)` with `x: in Float range 0.0 ..= 1.0` no longer gives I0002 from the builder: `convertValue` retypes a `Double` literal (or its negation) to `Float` and range-checks it (`isDoubleLiteral`). `floatrangepanic.l` passes the literal directly; census unchanged (3 of 3 functions from TIR, run by hand against a stage-1 build; the fixture's output and the `RangeViolated` panic are as before).

`tirOnlyFunctions` claims each instance's JVM method name (`claimInstanceName`): two heads that `erasedInstanceName` maps to one name (`f[param(A::Box,0)]`, `f[param(A__Box,0)]`) give a census fallback naming the clash instead of two methods of one name. Pinned by `tir_lower_names_jvm_self_test.l`.

Census before and after: no function changes family (the full `jvm-via-tir-e2e.sh` and the `compiler-self-tests-jvm*` censuses run in CI).
