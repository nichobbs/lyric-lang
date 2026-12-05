# D1129: the JVM TIR lowering lowers the numeric conversion methods, the `Option[Int]` string search and the slice and array conversions

Status: accepted (docs/70 phase 4b).

The builtin calls that were still fallbacks after D1127 are lowered as the AST lowering has them:

- `toInt`, `toLong`, `toDouble`, `toFloat` and `toByte` on a `Byte`, `Char`, `Int`, `UInt`, `Long`, `Float` or `Double` receiver, and `toChar` on a `Byte` or `Char` (the wider types' checked narrowing to `Char` was D1056). A `Byte` is masked to its unsigned value first, `toByte` keeps the low eight bits (a Lyric `Byte` is unsigned), and a `UInt` is zero-extended to a `long` before it becomes a `Long`, `Double` or `Float`. A `ULong` receiver stays on the AST path: its conversions to `Double` and `Float` need the unsigned reading.
- `s.indexOf(t)` and `s.lastIndexOf(t)` where `Std.String` is imported and the method spelling is the `Option[Int]` search: the host's `-1` is `None`, any other index `Some`.
- A slice's `.toArray()` is the identity (docs/01 section 2.7); an `array[N, T]`'s `.toSlice()` copies a primitive array into an `Object[]` of boxed elements (the loop of D1127) and any other array (an `ArrayList`) with `toArray`.

An `array[N, T]` indexed by a `Long`, `Byte`, `UInt` or `ULong` (docs/01 section 2.8) is range checked as a `Long` against `0 ..< N` and then narrowed to the `int` the JVM indexes by, panicking with the message of the `Int` check; the AST lowering narrowed with `l2i` first, so `a[4294967296]` read `a[0]`. `for c in s` over a `String` is a checker error (T0126), so it never reaches a backend and needs no lowering.

A `spawn` that captures an `array[N, T]` hands the task a copy (docs/01 section 2.8), made at the capture with the copy of `XArrayCopy`; a `Unit` value stored in a collection is the `null` that D271 makes it (the reading side already popped it; a `Unit` pattern binding and a `Unit` argument stay on the AST path, which 4b part 8 owns); a method returning `Self` lowers as any other.

A builtin that is still a fallback names its argument and result types in the census (`builtin Byte.wrappingAdd(Byte, Byte): Byte`), which the bare name did not.

Covered by `scripts/ci/jvm-via-tir/builtinconv.l`.
