# D1337: a buffer of arrays and an array of buffers lower from TIR on the JVM (docs/70 phase 4b part 17)

**Status:** accepted; implemented. Extends D226 (a buffer nested with an array copies on the first write to either level) and #9919.

## Problem

`buffer[array[N, T]]` and `array[N, buffer[T]]` stayed on the AST path (`a buffer of arrays`, `a copy of an array of buffers`, and behind them `a write through an element of a buffer`): the TIR lowering held a buffer as a handle over shared storage but copied neither the rows of a buffer of arrays when the storage became private, nor the buffers of an array of buffers when the array was copied, and it had no write through a buffer's element.

## Decision

- `emitListCopyEach` copies a list element by element: an array is copied as `emitArrayCopyOnStack` does, a buffer handle is shared as `emitBufferShare` does. The existing row-by-row copy of an array of arrays is this helper; a copy of an array of buffers is this helper with shared handles.
- `emitBufferUnique` takes the buffer's type; when its elements are arrays, the private storage it makes holds a copy of each row, so a write reaches only this handle's rows.
- A write to an element of an array that is an element of a buffer (`rows[0][1] = v`) makes the buffer private first (`makeBufferElementPrivate`) when the buffer expression is a side-effect-free place read, then writes the row the private storage holds. A field of a buffer element (`verts[i].x = v`) and a buffer expression with a side effect keep their fallback (`a write through an element of a buffer`).
- `a buffer of arrays` and `a copy of an array of buffers` are removed from `strictTolerated`.

## Verification

`scripts/ci/jvm-via-tir/bufarrays.l` (4 of 4 functions from TIR, output identical to the AST path: a write through a buffer of arrays and an array of buffers copy-on-write at both levels) and `buffer_self_test` on `--target jvm`.
