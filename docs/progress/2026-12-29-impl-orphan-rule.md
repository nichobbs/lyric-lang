# Orphan rule for `impl` (#10456, D1657)

`impl I for T` outside the packages that declare `I` and `T` is now T0266 on
every target.  Extern interfaces and types keep their previous rules, and a
protected type keeps T0136.  Reject cases `impl_orphan_foreign` and
`impl_orphan_builtin` cover it.  The dotnet and JVM lowering of the allowed
case (a local interface, a target from another package) is still open in #10456.
