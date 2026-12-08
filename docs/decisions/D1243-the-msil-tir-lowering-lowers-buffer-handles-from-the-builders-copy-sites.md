# D1243 - the MSIL TIR lowering lowers `buffer[T]` as the copy-on-write handle, from the builder's copy sites

**Status:** accepted; implemented (verified by `scripts/ci/msil-via-tir/buffers.l`).

`buffer[T]` (D185, docs/67 section 4.4) was a counted fallback of the MSIL TIR lowering wherever it appeared as a parameter, a local, a result or an index (about 60 functions of `buffer_self_test.l` and its relatives: "a parameter of type #-2[Int]"). Coordinator ruling 2026-12-08: lower the array and buffer TIR nodes directly in `Msil.TirLower`, with IL over temporary locals (no TIR-level hoisting, no shared `List` rewrite pass: the JVM uses real arrays), share the builder's copy-site marking from D1246 and do not duplicate it, and keep the panic text of the AST path.

## Decision

`Msil.TirLower` represents a buffer as the AST path does: `msilTyOf` maps `buffer[T]` (the checker's built-in, symbol id -2) to `List<List<T>>`, the handle whose first slot is the storage and whose second slot, present when the storage may be shared, is a copy of the first. The lowering is the JVM's of D1246 in IL:

- `b[i]` reads the storage at a checked index and panics with `index <i> out of range for buffer of length <n>`;
- `b[i] = v` and `b[i] op= v` evaluate the handle, the index and the operand first, make a marked handle take a private copy of its storage (`GetRange(0, Count)`) and drop the mark, then check and write;
- `XArrayCopy` of a buffer (the copy sites `buildExpr` marks since D1246) is a fresh handle over the same storage, both handles marked;
- `for x in b` marks the handle and iterates the storage it held when the loop began, so a write inside the body takes a private storage;
- `buffer.length`, `buffer.toSlice` (array-backed slices) and `Std.Buffer`'s `__lyric_buffer_as_list` / `__lyric_buffer_from_list` use the storage and a fresh one-slot handle.

A buffer of arrays and a write through an element of a buffer (an array or a record inside it) stay on the AST path: they need the nested copies of D226 ("a write through an element of a buffer"). Those are the only buffer fallbacks left.

## Verification

`scripts/ci/msil-via-tir/buffers.l` in `msil-via-tir-e2e.sh`: copy then write each way, `inout`, a record field, a `for` while the body writes, `Std.Buffer`'s `grow`, `toSlice` and `fromSlice`; outputs identical to the AST path's and as specified.
