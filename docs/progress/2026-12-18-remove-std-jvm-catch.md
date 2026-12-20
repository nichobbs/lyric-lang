# Remove Std.Jvm.catch (D1504, #10209)

`Std.Jvm.catch` could not be used on the JVM: its declaration did not parse and
its intrinsic no longer existed. It had no callers, so `std/_kernel/jvm.l` and
`jvm/self_test_b127.l` are deleted and docs/31, docs/32, docs/18 and
`STABILITY.md` updated. `JvmException` and the extern wrapping (Q-J013) stay.
