//! benchmarks/bench_slice_byte.l - a slice of a scalar at the host boundary and in a loop (D1521, D1524, #9245, #10187).
//!
//! On the JVM a `slice[Byte]` was an `Object[]` of boxed `Byte`s, so every byte that crossed to a host `byte[]` or back (a socket read, a
//! file, `String.getBytes`) was boxed or unboxed one element at a time; it is now a `byte[]` and a crossing is one bulk copy.  The socket-free
//! benchmark of that: `benchSliceByteCrossing` passes a 256 KiB slice to a host method that returns a `byte[]` and takes the result back
//! as a slice, a copy each way; `benchSliceByteSum` reads the same number of bytes in a loop, the baseline a crossing is compared to.
//! `scripts/ci/slice-byte-benchmark.sh` requires the crossing to cost no more than a small multiple of the loop.
//!
//! Run with: lyric bench benchmarks/bench_slice_byte.l --target jvm
@bench_module
package Bench.SliceByte

import Std.Core
import Std.Bench

extern type JArrays = "java.util.Arrays"

func makeBytes(n: in Int): slice[Byte] {
  var xs: slice[Byte] = []
  var chunk: slice[Byte] = [
    1.toByte(),
    2.toByte(),
    3.toByte(),
    4.toByte(),
    5.toByte(),
    6.toByte(),
    7.toByte(),
    8.toByte()
  ]
  var i = 0
  while xs.length < n {
    xs = xs.concat(chunk)
    chunk = xs
    i = i + 1
  }
  xs.slice(0, n)
}

// A 256 KiB slice crosses to a host `byte[]` method and back: two bulk copies on the JVM.
@bench
pub func benchSliceByteCrossing(): Unit {
  val xs = makeBytes(262144)
  var r = 0
  var total = 0
  while r < 20 {
    val ys: slice[Byte] = JArrays.copyOf(xs, 262144)
    total = total + ys.length
    r = r + 1
  }
  if total < 0 {
    println(toString(total))
  }
}

// The same number of bytes read in a loop: the baseline for the crossing.
@bench
pub func benchSliceByteSum(): Unit {
  val xs = makeBytes(262144)
  var r = 0
  var total = 0
  while r < 20 {
    var i = 0
    while i < 262144 {
      total = total + xs[i].toInt()
      i = i + 1
    }
    r = r + 1
  }
  if total < 0 {
    println(toString(total))
  }
}

// The same crossing and loop over `slice[Int]` and `slice[Double]` (D1524): a primitive array each, so a crossing is one bulk copy too (the
// boxing representation measured 72.8 ms for the `Int` crossing against 4.4 ms for `Byte`).
func makeInts(n: in Int): slice[Int] {
  var xs: slice[Int] = [1, 2, 3, 4, 5, 6, 7, 8]
  while xs.length < n {
    xs = xs.concat(xs)
  }
  xs.slice(0, n)
}

func makeDoubles(n: in Int): slice[Double] {
  var xs: slice[Double] = [1.5, 2.5, 3.5, 4.5, 5.5, 6.5, 7.5, 8.5]
  while xs.length < n {
    xs = xs.concat(xs)
  }
  xs.slice(0, n)
}

@bench
pub func benchSliceIntCrossing(): Unit {
  val xs = makeInts(262144)
  var r = 0
  var total = 0
  while r < 20 {
    val ys: slice[Int] = JArrays.copyOf(xs, 262144)
    total = total + ys.length
    r = r + 1
  }
  if total < 0 {
    println(toString(total))
  }
}

@bench
pub func benchSliceIntSum(): Unit {
  val xs = makeInts(262144)
  var r = 0
  var total = 0
  while r < 20 {
    var i = 0
    while i < 262144 {
      total = total + xs[i]
      i = i + 1
    }
    r = r + 1
  }
  if total < 0 {
    println(toString(total))
  }
}

@bench
pub func benchSliceDoubleCrossing(): Unit {
  val xs = makeDoubles(262144)
  var r = 0
  var total = 0
  while r < 20 {
    val ys: slice[Double] = JArrays.copyOf(xs, 262144)
    total = total + ys.length
    r = r + 1
  }
  if total < 0 {
    println(toString(total))
  }
}

@bench
pub func benchSliceDoubleSum(): Unit {
  val xs = makeDoubles(262144)
  var r = 0
  var total = 0.0
  while r < 20 {
    var i = 0
    while i < 262144 {
      total = total + xs[i]
      i = i + 1
    }
    r = r + 1
  }
  if total < 0.0 {
    println(toString(total))
  }
}
