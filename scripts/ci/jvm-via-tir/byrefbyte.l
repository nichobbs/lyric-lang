//! byrefbyte.l - `Byte` places passed by reference (docs/70 phase 4b part 13, D1262): the place is a `Lyric$Ref$B`, `get()` returns
//! the signed byte and every read masks it to the canonical unsigned value, for a local, a parameter passed on and a record field.
package ByrefByteViaTirJvm

import Std.Core
import Std.Console

record Pair {
  var lo: Byte
  var hi: Byte
}

func bump(b: inout Byte) {
  b = (b.toInt() + 200).toByte()
}

func fill(b: out Byte, v: in Byte) {
  b = v
}

func twice(b: inout Byte) {
  bump(b)
  bump(b)
}

func main(): Unit {
  var x: Byte = (100).toByte()
  bump(x)
  println(toString(x.toInt()))
  var y: Byte
  fill(y, (250).toByte())
  println(toString(y.toInt()))
  twice(x)
  println(toString(x.toInt()))
  var p = Pair(lo = (1).toByte(), hi = (255).toByte())
  bump(p.hi)
  fill(p.lo, (128).toByte())
  println(toString(p.lo.toInt() * 1000 + p.hi.toInt()))
}
