# D990 - The JVM bundle's TIR is built in one pass over every package, and a `Tir.Mono` instance is lowered in the package that calls it (docs/70 phase 4b, slice 27)

**Status:** accepted; implementation in progress (the bridge restructure and the instance lookup are the next commits on this branch). Refines D1001 (where an instance lives); supersedes only the placement in its item 2 and the registry order in its item 3, for the reason below.

## Context

D1001 settled that the JVM bridge runs `Tir.Mono` once over the whole bundle and places each instance in the package that declares its generic, with every instance signature registered before any codegen. Implementing it showed two things.

1. The AST path decides which functions a package's class contains: a function is lowered from TIR only as an override of a function the AST lowering would emit (`tirTryFunction`), because the AST lowering is the fallback for everything the TIR lowering cannot yet cover. `Lyric.Mono` specialises a dependency's generic into the package that calls it, so the AST class of the caller has `f__Int`, and the class of the generic's home has it only if the home itself calls it. An instance placed in the home and called from another package would have no AST function to override: the home class must then emit it from TIR alone, with no fallback if its body does not lower, while the callers already link to it.
2. A free function is `public static` on the JVM (`flags = 0x0009`) whatever its visibility in Lyric, so an instance lowered in the calling package links to the generic's package-private helpers like any other call into that package. Reason (a) of D1001 item 2 does not apply on the JVM.

## Decision

1. **One middle-end loop, then one TIR run, then one codegen loop.** `Jvm.Bridge` runs `runMiddleEnd` for the user package and every bundled package first (in the same order as before, so the generics the project packages carry in `allMonoFuncs` are replaced at the same points), all over one `DefPathInterner`. Signature registration and code generation, which depend on the signature registry, follow in a second loop with the same try/catch and registry rollback for an unreached package as before. The target-independent TIR passes (`?`, unsigned, loop invariants, contracts with the standard library's always on and the project's following the manifest) and `pipeMonoTirFunctionsOnly` then run once over every package that built, and the erasure pass follows.
2. **An instance is lowered in the package that calls it.** The instances package of the one `Tir.Mono` run is merged into the TIR unit of every package, and the lowering finds an instance by its mangled name (`f__Int`) and arity in whichever package's class the AST lowering emitted that name: the key's package test of `tirTryFunction` is waived for an instance key (a key whose function name carries `[`). The call from TIR to an instance resolves through the registry entry the AST lowering made for the caller's own specialisation, so no signature is registered from TIR, and a call whose callee is not registered falls back as any unresolved call does. `instancesByPackage` (D989) stays as the way a backend that wants an instance in its home can place one.
3. **A package whose TIR does not build stays on the AST path whole**, and a caller of one of its generics keeps the call generic and is tainted, so the caller falls back (D1001 item 4, unchanged).

## Tests

`scripts/ci/jvm-via-tir/` gets a two-package project fixture (a library generic called at a user type, one that calls a package-private helper, an instance that calls an instance of another package), run both ways by `jvm-via-tir-e2e.sh`.
