# D1523: a `buffer[T]` of a scalar keeps its elements in a primitive array on the JVM (#8821)

**Status:** accepted; implemented. Changes the storage of D1246 and D226 for scalar element types; the handle and the copy-on-write protocol are unchanged.

## Problem

A JVM `buffer[T]` was a handle over an `ArrayList` of boxed elements, so every element write allocated a box. `benchBufferInPlaceWrites` (a million writes into a `buffer[Int]`) took 9.33 ms and allocated 16,068,879 B per run, against 0.375 ms and 40,055 B for the same loop over an `array[10000, Int]`. A buffer exists for bulk numeric data (docs/67 section 4.4), which this made the slowest shape.

## Decision

1. The handle is as before: slot 0 is the storage, slot 1 (present only while shared) is the copy-on-write mark, the same storage reference. Only the storage changes.
2. A buffer whose element is a scalar other than `Unit` and `String` stores a primitive array, the one an `array[N, T]` of that element uses (`primArrayElemOf`): `int[]` for `Int` and `UInt`, `long[]` for `Long`, `ULong` and `Nat`, `double[]`, `float[]`, `boolean[]`, `char[]`, `byte[]`. Reads and writes are `Xaload`/`Xastore`, with the unsigned mask for `Byte`, so `UInt` and `ULong` keep the representation `array[N, T]` already gives them. Every other element type (records, strings, nested arrays, distinct types) keeps the `ArrayList` of boxed elements, as before.
3. Making the storage private copies it with `Arrays.copyOf` (a primitive) or a new `ArrayList` (the rest); the nested-array rows case is unchanged.
4. `toSlice` of a `buffer[Byte]` is one `byte[]` copy (D1521); of another scalar buffer, one boxing pass into the `Object[]` a slice is. `Std.Buffer` stays Lyric over `__lyric_buffer_from_list` and `__lyric_buffer_as_list`: the first converts the list to the primitive array once, the second boxes it back.
5. An erased element type (a buffer inside a member of a generic record: the JVM does not know `T`) has no J0010 fallback. Reads and writes go through the existing `__lyricErasedIndexGet/Set`, and length, copy and `toSlice` through `__lyricBufLen`, `__lyricBufCopy` and `__lyricBufToObjs`, which accept either storage. A handle an erased member built holds the list `Std.Buffer` made; a concrete reader converts it once, through `__lyricBufPrim_<desc>`, which writes the primitive array back as slot 0.

## Measured

`lyric bench --target jvm benchmarks/bench_buffer.l --runs 20 --warmup 3`, one machine, before then after: `benchBufferInPlaceWrites` 9.33 ms and 16,068,879 B per run, then 0.36 to 3.97 ms (the JIT decides how far the loop is optimised, so the ratio to the array loop swings between 1.5x and 16x from run to run) and 120,231 B per run (the buffer itself). `benchBufferCopyOnFirstWrite` 1.49 ms and 8.05 MB, then 1.2 to 1.6 ms and 8.09 MB (the copy is the array copy in both); `benchBufferPassIn` is unchanged.

`scripts/ci/buffer-benchmark.sh` (run by `jvm-via-tir-e2e.sh`) fails when the bytecode of a `buffer[Int]` loop calls `Integer.valueOf` or `Integer.intValue`, when the in-place write loop allocates more than 1 MB per run (a return to boxing measures 16 MB), and when the loop costs more than 16x the array loop on the best of three runs (boxing measured 25x).

## Verification

`lyric-compiler/lyric/buffer_elems_self_test.l` (dotnet, JVM and native batches): one case per scalar element type for reads, writes, compound writes, copy-on-write with a buffer written through both handles, iteration and `toSlice`; generic functions and a generic record's erased members at every element type; a record element as the boxed control. `lyric-compiler/jvm/buffer_erased_slice_jvm_self_test.l` covers `toSlice` from an erased member. The existing `buffer_self_test.l`, `buffer_spawn_self_test.l` and `buffer_panic_self_test.l` pass unchanged.
