# D1358: the MSIL TIR lowering passes a closure to a C callback through the trampoline the pipeline adds (docs/70 phase 4c part 18)

**Status:** accepted; implemented. Extends D229 (C callbacks) and the typed IR's `CvCallback`, `CvClosureAsPointer` and `CvUserdataSlot`; the JVM's counterpart is D1249.

## Problem

A call of an `@library` C binding with a closure for a callback parameter kept its function on the AST path ("a conversion: another kind of func(...) to ..."): `Std.PluginWasmBind.bindInstantiate` in the standard library and every function of `extern_callback_self_test.l` that passes a closure to C.

## Decision

`lowerKnownCallWith` lowers the three conversions of a binding's arguments as the AST lowering's `__lyric_cb_*` intrinsics do:
- `CvCallback`: the closure is evaluated for its effects and replaced by `ldftn` of the binding's trampoline for that parameter, `<package>.__lyric_cbt_<binding>_<index>`, the `UnmanagedCallersOnly` method `pipeCBindingsToFuncs` adds and the code generator already emits (`TirLowerEnv.funcToken` finds its MethodDef).
- `CvClosureAsPointer`: the closure is pinned by `GCHandle.Alloc` and passed as the `native int` of the handle, which is left in a local; after the call each non-zero handle is freed.
- `CvUserdataSlot`: the same `native int`, no code.

`strictTolerated` loses its last callback reason.

## Verification

`scripts/ci/extern-callback-e2e.sh dotnet` (existing, run in CI on dotnet): `extern_callback_self_test.l` is 23 of 23 from TIR with the same results as the AST build (it was 14 of 23); the standard library bundle's census loses `bindInstantiate`.
