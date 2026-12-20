# D1342: the MSIL TIR lowering types a slice of a host class as the AST lowering does (docs/70 phase 4c part 17)

**Status:** accepted; implemented. Extends D976 and docs/66 (host types in the TIR lowering).

## Problem

A function that held a `slice[Task]` or a `slice[Assembly]` (`Std.Task`'s `snapshot` and `taskWhenAll`, `Std.AnnotationMetaHost`'s `loadedAssemblies` and `hostAnnotationMetaDocuments`) stayed on the AST path with "a call result of type slice[extern ...]" or "a local of type slice[extern ...]": `msilTyOf` had no element type for a slice of a host class.

## Decision

`sliceListElemTy` gives a slice of a host class the element type of the class, so the slice is `MArray` of it as in the AST lowering: `T[]` in a signature, a genuine array or the erased `List` behind it at run time, read through `IList` and `ICollection` as every non-scalar slice already is. `System.Object` is excluded: a call of a host member over `object[]` (`String.Join`) faults at run time from TIR (a segmentation fault in the repro), and the AST lowering itself is unreliable there, so a slice of `object` stays on the AST path (`Std.PluginTrustedHost` is the one stdlib function left on it).

## Verification

`scripts/ci/msil-via-tir/host_slices.l` (7 of 7 from TIR, output identical to the AST build: an empty `slice[Task]`, a real `Assembly[]` from `AppDomain.GetAssemblies`, `toArray()` of a `List[Task]`, `Task.WaitAll` and `Task.WaitAny` over it, `length`, `for`). The census of the standard library bundle drops four functions (`Std.Task` two, `Std.AnnotationMetaHost` two); `annotation_meta_tests` (9), `http_async_tests` (8), `http_async_concurrency_tests` (3) pass and `task_tests` prints the same output against a stdlib bundle built with via-TIR.
