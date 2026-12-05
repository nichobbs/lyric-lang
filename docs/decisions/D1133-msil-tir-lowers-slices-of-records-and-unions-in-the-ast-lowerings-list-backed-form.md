# D1133: `slice[T]` of records, unions and other class elements is lowered from TIR on dotnet in the AST lowering's List-backed form (docs/70 phase 4c, part 7, slice 1)

**Status:** accepted; implemented. Extends D976 and D1103.

## Context

D976 lowers `slice[T]` of a scalar or `String` as a genuine CLI array `T[]`. Every other element type keeps the AST lowering's erased form (docs/59, #2539): a `List<object>` behind a `T[]`-typed signature. The ecosystem census named about 30 functions that hold such a slice (`slice.length`, `for`, element and field reads, literals, parameters and record fields), so they stayed on the AST path.

## Decision

1. **During the transition the TIR lowering builds and reads the AST lowering's representation exactly**, because TIR- and AST-lowered functions exchange these values in both directions (the same rule as the delegate ABI of D979 and the JVM's `slice[Byte]`). `sliceListElemTy` gives the element type of a slice of a record, union or other class (`MClass`); `msilTyOf` maps it to `MArray(elem)`, the signature type the AST lowering gives.
2. **Reads go through `IList`, literals through `List<object>`, `length` through `ICollection`**: a literal is `List<object>` filled by `Add`, an index read is `IList.get_Item` then a cast to the element class, `length` is `ICollection.get_Count`, and `for x in slice` reads the count once and each element by index (`lowerForSlice` takes a `listBacked` flag rather than a second copy of the loop).
3. **The element-type predicate is shared, not copied.** `sliceElemHasArrayTokenMsil` moves from `codegen.l` to `lowering.l` and `sliceElemTy` uses it, so both lowerings decide from one definition which elements are real arrays.
4. **`append`, `concat` and `slice` of a List-backed slice, and elements that are not classes (for example tuples, generic instantiations and nested slices), still fall back** with their reason.
5. **Unification is one tracked change.** Making these slices real `T[]` arrays is a change at the sites that call `sliceListElemTy` in `tir_lower.l` once the AST lowering is deleted (nichobbs/lyric-lang#9738, #2539, docs/59).

## Verification

`scripts/ci/msil-via-tir/slices_listbacked.l` (a record slice and a union slice: literal, `length`, index and field read, `for`, parameter, record field, returned across a function boundary) is run by `msil-via-tir-e2e.sh` with no fallback and identical output on both lowerings. The on/off per-file diff of `make test-emitter` covers `slice_literal_binding_array`, `slice_fastpath_listbacked_dotnet` and `lambda_gaps_batch`.
