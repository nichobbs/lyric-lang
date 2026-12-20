# The native heap suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_heap_self_test.l` no longer calls `codegenNativePackage`. Run cases use `compileToNativeWithFlags`; the two wasm32 layout cases read the `.ll` the whole pipeline keeps for the wasm32 triple. 46 cases pass; no IR assertion changed.
- The bridge type-checks what the direct entry never did, so the programs were corrected: `import Std.Collections` where `List`/`Map` appear; the `printlnShim` (a user `println` over the lyric-rt console externs) is gone because `println` is a reserved built-in, so the programs use it directly; the UFCS cases use the dot-named form (`func Pair.total(self: in Pair, ...)`, `func Maybe.unwrapOr[T](self: ...)`), because a plain function is no longer bound by `p.f(...)`; the `nativeAddrOf` case is `@unsafe_ffi` (N0100).
- "non-exhaustive match panics" was deleted. Its program (`match n { case 1 -> 10 }` over an `Int`) is rejected by the checker (T0016, "add a wildcard `_` arm") before any backend runs, so the runtime abort it pinned is unreachable for a checked program; the direct entry had skipped the check.
