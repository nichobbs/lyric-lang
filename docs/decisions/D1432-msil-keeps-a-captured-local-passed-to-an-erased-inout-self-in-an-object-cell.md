# D1432 - MSIL keeps a captured local passed to an erased `inout Self` in an `object` cell (docs/70 phase 4c part 25)

**Status:** accepted; implemented (closes the seven `closure_captured_var_byref` refusals of the strict census, D1403).

## Context

An interface method that takes `Self` by reference has the parameter erased to `object&` (#7783). D1415 passes a plain local through a temporary of the parameter's type and narrows it back after the call. That copy cannot serve a local a closure captures: the `var` lives in a shared heap cell the closure writes during the call, and a copy written back afterwards overwrites the closure's write. Those calls stayed on the AST path.

## Decision

A captured local that a call passes as an `out` or `inout` argument to a parameter the callee erased to `object&` (the local's type being one `erasedByrefTemp` accepts: a class, `String`, a closed generic, a concrete list or map) keeps its cell with an `object` field instead of a typed one.

- `LamState.objCells` is found by a prescan over the function body (`objectCellIdsOf`, which resolves each call's callee through `TirLowerEnv.callees`); it is shared by the function and its lambdas, so the closure reads the same cell class.
- `declareVar` makes the cell with `cellClassFor(c, MObject)`; the slot type stays the variable's own type.
- The argument is the address of the cell's `v` field, an `object&`. The callee and the closure therefore see each other's writes while the call runs, and no write-back exists.
- `loadLocal` narrows every read of such a cell with `emitUnboxFromErased`, as a read through an erased parameter does; a store needs no conversion.

The same local passed to a typed `T&` parameter of another call is copied into a temporary of the class that is stored back after the call, as the AST lowering's cell argument does (an `object&` is not a `Cell&`: managed pointers are invariant); `ilverify` found the mismatch in `closure_captured_var_byref_self_test`'s `captured record passed to both an erased inout Self and a typed inout`.

A captured local that no call passes to an erased parameter keeps its typed cell and the address of its field, as before.

## Verification

`scripts/ci/msil-via-tir/captured_inout_cell.l` (5 of 5 from TIR, same output as the AST build: a closure replacing the variable during the call, and a callee replacing it that the closure then reads). Under `LYRIC_MSIL_TIR_STRICT=1`, `closure_captured_var_byref_self_test.l` and `inout_array_element_self_test.l` build and pass.
