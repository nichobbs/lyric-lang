# D899: the native TIR lowering takes the built-in `buffer[T]`

Status: accepted (docs/70 phase 4a, part 12; D520 slice 59).

## Decision

`buffer[T]` (the reserved type id -2, D185) lowers from TIR instead of staying on the AST path. The layout is the code generator's `__buffer<T>` block, `{ header, i64 len, i64 elem_size, [0 x T] data }`; it registers the struct per element type through the same `need*` retry the list, map and task types use (`TirFallback.needBuffers`, `TirLowerEnv.buffers`), and hands the lowering each element's byte size (`bufferSizes`), which only the code generator can compute.

- **Reads and writes** (`IkBuffer`): the element is addressed through a GEP, never by loading the block. The bounds check is emitted by the lowering with the AST path's message (`index 3 out of range for buffer of length 3`): the contract pass inserts that check into the AST the path builds, not into the AST TIR is built from, which is why arrays emit their own too.
- **Copy on write** (docs/67 §4.4): a write to `b[i]` evaluates the index and the value first, then makes the storage unique at the place that holds the buffer (a variable or field: one load and a branch when nothing else references it, `lyric_buffer_unique` stored back and the old block released otherwise), then stores. The element write needs a place, so a write to an element of a call result stays unsupported.
- **`for x in b`** holds the buffer it started with (a reference tracked in a scope of its own, released at every exit), so a write to the variable inside the body copies and cannot change what is iterated.
- **`withPointer` and `withMutPointer`** (D187) lend the packed elements as a `NativePtr[T]`; `withMutPointer` makes the storage unique first. The closure call is the one `lowerIndirect` makes, now shared as `emitClosureCall`.
- **`buffer.length`** is the length word read as an `Int`.

`Std.Buffer`'s `__lyric_buffer_from_list`/`__lyric_buffer_as_list` need no lowering of their own: the contract pass rewrites them before TIR is built (`array_ops.l`).

Two small neighbours land with it because the buffer self-test exposed them. `nativeLoadByte` and `nativeStoreByte` (D161) are lowered. A lambda that captures a `var` it only reads is a by-value capture, as on the AST path (which rejects a lambda that writes the capture: native closures capture by value); the builder marks every captured `var` as `CmByRef`, so the lowering now keeps "a lambda that mutates a captured variable" for a lambda whose body assigns the local, passes it as an `out` or `inout` argument, or writes an element of the buffer it holds, which is the AST path's `assigned` set.

Two more fixes surfaced by the sweep. A C callback's userdata slot is the first `NativeUserdata` parameter, else the trailing `NativePtr[Byte]` (the AST path's rule); the TIR lowering took the first `NativePtr[Byte]`, which swapped the arguments of a callback such as `(NativePtr[Byte], NativePtr[Byte]) -> NativePtr[Byte]` once `nativeLoadByte` let that function lower from TIR. `nativeKeepCallback` and `nativeReleaseCallback` (D229) are lowered: a retain and a release.

Covered by `scripts/ci/native-via-tir/buffers.l` in `native-via-tir-e2e.sh` (every function from TIR, the same output as the AST path, a clean AddressSanitizer run), `llvm_buffer_self_test.l` with TIR on, and the `Std.Parallel` tests, which went from eight fallbacks to none.
