# D1353: the MSIL TIR lowering passes a slice of a host class as a genuine array and lowers `externAsObject` (docs/70 phase 4c part 18)

**Status:** accepted; implemented. Extends D1342.

## Problem

D1342 gave a slice of a host class the AST lowering's element type but left `System.Object` out: a call of a host member over `object[]` (`String.Join`, `MethodBase.Invoke`) faulted at run time from TIR. The cause was the literal: an erased slice of a class is a `List<object>` behind a `T[]`-typed signature, and a `List` handed to a host member that declares `object[]` is not an array (the runtime reads it as one). `Std.PluginTrustedHost.trustedHostNewServer` (a `slice[NetObject]` literal passed to `MethodInfo.Invoke`, and `externAsObject`) was the one stdlib function left on the AST path for it.

## Decision

- `sliceListElemTy` gives `System.Object` its host class element like every other host class.
- A slice literal of a host class element is built as a `List<T>` of the class and ends in `ToArray()`, so what reaches a host member is a genuine `T[]`; every read of the slice (`length`, indexing, `for`) goes through `IList` and works on an array as before. A slice of any other class element keeps the erased `List<object>` form.
- A host array (`array of T` spelled by the checker as a host type) of a host class is `MArray` of the class, as a slice of it is, so an auto-FFI member call such as `entryPoint.Invoke(target, args)` takes the slice.
- `externAsObject(x)` lowers as the AST lowering has it: the operand, boxed when it is a host struct, a reference as it is.

## Verification

`scripts/ci/msil-via-tir/host_object_slice.l` (5 of 5 from TIR: an empty and a two-element `slice[Object]` literal, `MethodBase.Invoke` through a stub and through a member call over the slice, `externAsObject`). A `String.Join` over the literal, which faulted before, runs from TIR; the AST lowering still faults on it, so the fixture leaves it out. The census of the standard library bundle loses `trustedHostNewServer`.
