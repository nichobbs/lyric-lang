# The native inout suite builds through the bridge pipeline (docs/70 phase 4a, suite migration)

## What shipped

- `llvm_inout_self_test.l` compiles each program with `compileToNativeWithFlags` and runs it. 19 of 19 pass with `LYRIC_NATIVE_VIA_TIR=1`, under ASan where the case asked for it.
- Its diagnostic cases read the front end's errors through `checkSourceTypesNative` (the in-process, collecting entry the bridge already has) and a codegen refusal through the contained `Emitter.emit` diagnostic, then assert on the code and message. Several diagnostics are now the checker's, raised earlier: an element of a `List` passed by reference is `T0085`, an `Int` for an `inout`/`out Long` is `T0043` (D916), and an `inout Self` argument of another type through an interface value is `T0232` (D917); the codegen's `N0023` for that case is no longer reachable from a program that type-checks.
- Source errors the checks exposed in the programs: a missing `import Std.Collections`, and a protected type's interface method written as an `entry` with an empty impl, which is now written as the user writes it (a `func` in the impl).
