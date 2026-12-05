# D1073: the native AST lowering path is deleted; a function the TIR lowering refuses fails the build

Status: accepted (docs/70 phase 4a, #8613; follows D520, D1067-D1072, D1075-D1077, D1108-D1109).

## Context

`--target native` lowered every function from TIR first and fell back to the AST lowering (`lowerFunction` and the call graph under it in `llvm_codegen.l`) for a function the TIR lowering refused. D1076, D1108 and D1109 removed the last reasons a covered program reached the fallback (module values, generic impl vtables, the instance fallback to `ensureFnInst`). The census (`LYRIC_NATIVE_VIA_TIR=1`, `--via-tir`) showed none left in the native suites, the graphics, window, text, game and UI jobs, and the bundled standard library.

## Decision

1. `codegenNativeBundle` builds every function from its TIR. A function the lowering refuses is a hard error, `Lyric.LlvmCodegen: <package>.<function> cannot be lowered for --target native: <reason>` (N0007), carrying the census reasons. `LYRIC_NATIVE_TIR_SKIP` is removed.
2. `instantiateTirFnInst` no longer falls back to `ensureFnInst`; an instance whose TIR body does not lower leaves the call that needs it to fail with its reason.
3. The native `viaTirRequested` switch is removed: the bridge always builds the TIR. `--no-via-tir` still selects the AST path on the JVM and .NET backends (4b, 4c) and is accepted and ignored for native; `--via-tir` still prints the native census.
4. The functions reachable only from the AST lowering (337 functions, about 12.9k of the 25.9k lines of `llvm_codegen.l`, found by a call-graph walk from the TIR entry points) are deleted.
5. The AST path was the specification of what is an error, so the sweep of the deletion found and fixed what the TIR lowering had left to it, rather than reinstating a fallback:
   - `list.__lyric_buffer_from_list()` and `buffer.__lyric_buffer_as_list()` (`Std.Buffer.filled`, `grow`, `toSlice`) lower from TIR;
   - ordinary generics of `Std.CollectionsHost` (`dictForEachEntry`, so `Std.Collections.mapPutAll`) are instantiated from TIR, only its body-less externs and the reserved accessors are excluded;
   - a generator is refused with the N0099 diagnostic the AST path gave (async and synchronous variants);
   - a captured variable passed by reference inside a lambda is N0024 at the argument (the lambda is no longer refused before its body is lowered).
   - a pruned dependency package carries its own TIR, so its functions lower in the unit loop;
   - the numbered helpers appended to the AST after the TIR is built (`__lyric_str_N`, `__lyric_range_N`) are not emitted: the TIR carries the rendering and the range check at the use, and a stray reference to one would be a link error (monomorphised `__lyric_str_<instance>` renderers have TIR bodies and are lowered);
   - a call through an interface method on a concrete receiver upcast for the call, with an `out`/`inout` `Self` argument, binds to the implementing member of the `impl` (the cell protocol of a call through an interface value needs an interface-typed place);
   - protected types are known type arguments of instances (`Option[Protected]` from `mapGet`), `NativePtr[T]` is an instance argument, and a typed `NativePtr` stored in a field the layout erases to `i8*` is bitcast;
   - a private helper copied into another package (`__priv_<Pkg>_<name>__copy`) lowers under its own name, so its constants and closures do not repeat the original's;
   - a vtable that cannot be built from its TIR impl is a hard error naming the impl, the member and the reason.
6. The panic-text checks of `native-via-tir-e2e.sh` and `native-via-tir-overflow-e2e.sh`, which compared the AST build's message with the TIR build's, assert the message literally (the text the AST path printed). `native-fallback-report.sh`, which only measured the AST fallback, is retired and its CI call sites run the wrapped scripts directly.

## Consequences

Native has one lowering. A program the TIR lowering cannot lower fails the build naming the function and the construct, which is the signal the next gap needs. D1110 records the contract rule fix (5) shares with the other backends.
