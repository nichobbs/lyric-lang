# D1042: native `NativeWeak[T]` locals, signatures, construction and `upgrade()` lower from TIR

Status: accepted (docs/70 phase 4a, #8613; follows D1041).

## Decision

The strict census showed `NativeWeak` in 12 functions of the native sweep: locals, parameters and returns of `NativeWeak[T]` (and of a `List`/`Dictionary` of them), the `NativeWeak(x)` construction and `w.upgrade()`.

- `tyToN` maps the extern type `lyric.native.NativeWeak`1[T]` to the weak marker pointer the code generator names for its target (`weakNType`), registered through the same need/retry protocol as `Task[T]` and `buffer[T]` (`TirLowerEnv.weaks`/`needWeaks`, `TirFallback.needWeaks`). A target that is not a heap reference stays unsupported.
- `isRefN` counts the marker as a reference, and `retainRef`/`releaseRef` take the weak-count variants (`lyric_weak_retain`/`lyric_weak_release`) for it, so locals, temporaries and fields are counted exactly as on the AST path.
- `NativeWeak(x)` bitcasts the target to the marker and takes one weak count (an owned value). `w.upgrade()` calls `lyric_weak_upgrade`; on success it builds `Some(target)` (the case takes its own strong count) and releases the count the upgrade took, otherwise it builds `None`. The `Option[T]` layout is the registered union of the result type.

## Consequences

`llvm_heap_self_test.l` and `llvm_project_self_test.l` lower their `NativeWeak` functions from TIR, under AddressSanitizer in the existing ARC cases. The AST path's `lowerWeakUpgrade` is dead once the AST path is deleted.
