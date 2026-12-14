# D1423 - MSIL lowers `toSlice` of a bracket literal and `slice(start, end)` of a list-backed slice from the typed IR (docs/70 phase 4c part 23)

**Status:** shipped (#10045 and #10047: `array.toSlice` and `slice.slice`)

Builtins the census of D1403 found refused (`slice.concat` and `==` of slices were behind them):

- `[1, 2, 3].toSlice()` and `(["a", "b"]).toSlice()`. A bracket literal is already the slice of its elements, so its receiver is a slice, not an `array[N, T]`, and `array.toSlice` (which copies an array into a slice) had no case for it. A slice is immutable, so the call is the value itself; the case applies when the receiver's type is the call's.
- `slice(start, end)` of a slice whose elements are classes or functions, held as the AST lowering's `List<object>` behind the slice type (D1133). Only `append` and `toList` of such a slice lowered. `lowerListSliceSlice` checks `0 <= start <= end <= length`, with the panic message the array slices use, and copies `start ..< end` into a fresh `List<object>`, so the new slice shares nothing with the old. `concat` of two such slices is a fresh `List<object>` of both, and `==` and `!=` of two slices compare the references (#8218), as the AST lowering does.

`scripts/ci/msil-via-tir/slice_builtins.l` (registered in `msil-via-tir-e2e.sh`, 6 of 6 lowered from TIR; the last call leaves the range and exits 134) covers the literal, a slice of records, a slice of functions, `concat`, `==` and the panic. `fixed_array_self_test.l` and `slice_func_elem_self_test.l`, `slice_func_unit_elem_self_test.l` were the census's refusals.
