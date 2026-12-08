# D1244 - the MSIL TIR lowering compares arrays of strings, unions and arrays, lowers `slice.toList`, and gives instances `out` and `inout` parameters

**Status:** accepted; implemented (verified by `scripts/ci/msil-via-tir/array_eq.l`, `buffers.l` and the census).

Three of the gaps tracked in #9859, each a counted fallback of the MSIL TIR lowering:

- **Equality of arrays.** D1241 compared arrays of scalars. `emitArrayEqOnStack` now compares an array of `String`s or of unions by `Object.Equals` (the `Equals` every case class carries, D1136) and an array of arrays by the same loop in turn. An array of records stays a fallback: a record's equality is its own (D157) and has no single IL form.
- **`slice.toList`.** The array-backed slice is read into a fresh `List<T>` by the loop the AST lowering emits (`lowerSliceToListMsil`).
- **Instances with `out`/`inout` parameters.** The header of a `Tir.Mono` instance gave every parameter by value. A by-reference parameter is now a managed pointer in the instance's signature (`tirParamByRefs`), and the callee records the pointee type, as for every other function.

## Verification

`array_eq.l` and `buffers.l` in `msil-via-tir-e2e.sh`; the census of the compiler self-tests no longer lists "an out or inout parameter" among instance fallbacks.
