# D1514: a `slice[Byte]` is a primitive `byte[]` on the JVM (docs/70 phase 4b, #9245)

**Status:** accepted; implemented. Changes D991 and D1024 for `Byte` (a slice was an `Object[]` of boxed elements, a `slice[Byte]` one of `java.lang.Byte`); `Int`, `Long`, `Double` and the other primitive element types follow the same mechanism in a later change (#10187).

## Problem

Every byte that crossed to a host `byte[]` or back (`Std.TcpHost` reads and writes, files, `String.getBytes`) was boxed or unboxed one element at a time, 2-3 ns each. A JFR profile of the loopback echo put nearly all CPU there: on the same machine dotnet moved 284 and 754 MiB/s at 16 KiB and 256 KiB messages and the JVM 87 and 159 (3.3x and 4.8x slower), which kept `Std.TcpHost` from the 2x bar of docs/73 S1 and `lyric-web` from the memory gate of S4.

## Decision

1. A `slice[Byte]` is a `byte[]`. Every other slice is the `Object[]` it was. The element read is `baload` masked to the canonical unsigned `Int`; `length`, `append`, `concat`, `slice(a, b)`, `toList`, `for`, the literal, `array.toSlice` and `List.toArray` have `byte[]` forms (`Jvm.TirLower`, `lowerSliceBuiltin` and its neighbours). `==` of two slices stays the reference comparison it always was (#8218).
2. A `slice[T]` over a type parameter is an erased `Object` slot, as a bare `T` is, because at run time it is a `byte[]` (`T = Byte`) or an `Object[]`. `Tir.Erase.erasesToObject` says so, so the existing `CvErase`/`CvUnerase` nodes mark every crossing into and out of such a slot, and the AST-side descriptors agree (`typeExprToJvmErasedExtern`, `slice[T]` is `Object`; `typeExprToJvm`, `slice[Byte]` is `[B`). A body that still sees `slice[T]` (an erased member) reads it through `__lyricAsObjs`, which boxes a `byte[]` into an `Object[]`; an unerase to a `byte[]` goes through `__lyricAsBytes`, which accepts the `byte[]`, an `Object[]` of boxed `Byte`s that erased code made, or the `List` an AST bracket literal is. Both are package helpers emitted only when used.
3. Host aliasing: a host `byte[]` crossing is always a bulk copy (`Arrays.copyOf`), in both directions: the host's array handed to Lyric (`CvFromHost`) and a slice handed to a host (`CvBoxToHost`) are copied, as are a `byte[]` parameter an `impl` member of a host interface receives and the `byte[]` it returns. A slice is an immutable value, so no host that keeps or writes into an array it was given can change one, and no audited-kernel exemption is needed: a copy is a memcpy, the cost the element loop was never close to. An array a host call returns that goes straight to another host call is still passed as it is (`in.read(buf.array(), 0, n)` fills the kernel's own buffer).
4. Tir.Build and Tir.Mono are unchanged: the type is still `slice[Byte]`; this is a representation the JVM lowering chooses, so MSIL and native are untouched.

## Measured

`benchmarks/tcp_host/tcp_loopback.l`, one machine, JVM before and after, with dotnet for the ratio: 16 KiB 87 then 234 MiB/s (dotnet 284), 256 KiB 159 then 582 (dotnet 754); latency and the small messages unchanged. `benchmarks/bench_slice_byte.l` (`lyric bench --target jvm`): twenty crossings of a 256 KiB slice to a host method and back, min of five runs, 4.4 ms, against 2.0 ms for the loop that reads the same bytes; the same crossing of a `slice[Int]`, which still boxes, is 72.8 ms. `scripts/ci/slice-byte-benchmark.sh` fails when the crossing costs more than 16x the loop (2x to 5x now, about 36x with boxing) and when the bytecode of a crossing calls `Byte.valueOf` or `Byte.byteValue`; it runs in `jvm-via-tir-e2e.sh`.

## Verification

`lyric-compiler/jvm/slice_byte_jvm_self_test.l` (JVM and dotnet batches): the builtins; a `slice[Byte]` through a generic function's `slice[T]` parameter and result; a generic record field and union payload of type `slice[T]`; a closure capture and a lambda over `slice[T]` called at `Byte`; an `impl` of a generic interface at `Byte` taking and returning `slice[T]`; async results, `spawn` and `Task`; `List`, `Option` and `Result` holding slices; UTF-8 bytes. `scripts/ci/jvm-via-tir/slicebyte-restored` (in `jvm-via-tir-project-e2e.sh`): a restored dependency's generics over `slice[T]` instantiated at `Byte` in the consumer.
