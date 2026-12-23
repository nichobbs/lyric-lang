# Wire factory calls take named arguments and are type-checked (#10344)

`App.bootstrap(who = "there")` was an internal compiler error (I0002). The
checker did not validate wire factory calls at all, so a missing, extra or
wrongly typed argument was I0002 too. `Lyric.TypeChecker` now checks them like
any other call (T0042, T0043), and the TIR builder binds named arguments to
their `@provided` members, evaluating them in the order written.

Covered by `wire_di_self_test.l` (dotnet, JVM and native) and
`typechecker_self_test.l`.
