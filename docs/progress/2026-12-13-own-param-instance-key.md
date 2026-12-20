# 2026-12-13: an erased own-parameter instance is recognised in any argument position (D1389)

`isOwnParamInstanceDiag` (D1389) recognised the JVM policy's erased instances at a member's own type parameters by `[param(` in the
instance key, which only matches when the parameter is the first type argument. `newMap[String,param(Sinks::mapAdd(Sinks[T]),0)]`
(`generic_closure_self_test.l`, JVM) has it second, so its `closed-type` failure was reported as M0007 and broke the JVM generics
self-test batch on main. The key now matches `,param(` too; `closed-type` on an instance with closed arguments, and every other rule,
still fire (unit test in `tir_mono_self_test.l`).
