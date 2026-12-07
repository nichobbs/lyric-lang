# 2026-12-07: a JVM `impl` of an interface of its own file lowers from TIR (D1159, #9737)

docs/70 phase 3c part 11, slice 1.

- `Jvm.TirLower.tirTryMethod` no longer takes `inheritsContracts`, and `ifaceMayHaveContracts` is gone: the builder's `inheritsKnown` decides. The fallback `an impl method of an interface method with contracts` (73 functions in the 2026-12-07 corpus census) no longer exists.
- `jvm-via-tir/ifacecontracts.l` pins it, with the violated inherited `ensures:` panic compared with the AST path's; `collfallbacks.l` loses its case.
