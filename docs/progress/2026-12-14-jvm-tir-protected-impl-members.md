# JVM: impl members of a protected type lower from the typed IR (docs/70 phase 4b part 22, D1408)

The builder gives an `impl` member of a non-generic protected type the type's invariants, and `tirTryProtectedMember` lowers it as the locked entry the contract elaborator made of it. This removes the largest family of `no TIR body` fallbacks of the JVM census (the in-process cache, session and dead-letter stores, and the protected test types). Verified by `scripts/ci/jvm-via-tir/protectedimpl.l`.
