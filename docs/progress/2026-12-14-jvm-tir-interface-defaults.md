# JVM: the default methods of a non-generic interface lower from the typed IR (docs/70 phase 4b part 22, D1419)

The builder builds each default body of a non-generic interface as a member, and the JVM interface emission asks the typed IR for it before the AST lowering. Generic-interface defaults stay on the AST path (tracked on #8613). Verified by `scripts/ci/jvm-via-tir/ifacedefault.l`.
