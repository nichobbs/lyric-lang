//! boundschecks.l - the checks the AST lowering makes at a boundary, lowered from TIR on the JVM (docs/70 phase 4b, D1128): `slice(start,
//! end)` panics on a range outside the slice, `s[i]` panics on a surrogate half, and a host array that is converted to a slice only to be
//! passed back to the host is passed as it is, so a host that fills it fills the caller's array.  Also: range patterns on `Float` and
//! `Double` scrutinees, a compound assignment whose right-hand side writes the same element, and the process argv.
package Fixtures.BoundsChecksViaTir

import Std.Core
import Std.Console as Console
import Std.Collections
import Std.Environment as Environment

extern type JByteBuffer = "java.nio.ByteBuffer"

extern type JRandom = "java.util.Random"

func sliceMessage(xs: in slice[Int], a: in Int, b: in Int): String {
  var msg = "no panic"
  try {
    val _ = xs.slice(a, b)
  } catch Bug as e {
    msg = e.message
  }
  msg
}

func surrogate(s: in String, i: in Int): Bool {
  var hit = false
  try {
    val _ = s[i]
  } catch Bug as e {
    hit = e.message.contains("surrogate")
  }
  hit
}

func fill(r: in JRandom, buf: in JByteBuffer): Unit {
  r.nextBytes(buf.array())
}

func filled(): Bool {
  val r: JRandom = JRandom.new(42i64)
  val buf: JByteBuffer = JByteBuffer.allocate(16)
  fill(r, buf)
  var any = false
  for b in buf.array() {
    if b != 0.toByte() {
      any = true
    }
  }
  any
}

func band(f: in Float): Int {
  match f {
    case -1 ..= 0 -> 0
    case 1 ..< 2 -> 1
    case _ -> 2
  }
}

func bandD(d: in Double): Int {
  match d {
    case 0 ..= 1 -> 0
    case _ -> 1
  }
}

func rewriteFirst(xs: inout array[3, Int]): Int {
  xs[0] = 999
  5
}

func compound(): Int {
  var xs: array[3, Int] = [10, 20, 30]
  xs[0] += rewriteFirst(xs)
  xs[0]
}

func main(): Int {
  val xs: slice[Int] = [1, 2, 3]
  Console.println(sliceMessage(xs, 1, 3))
  Console.println(sliceMessage(xs, 2, 0))
  Console.println(sliceMessage(xs, -1, 2))
  Console.println(sliceMessage(xs, 0, 100))
  val s = "aé😀z"
  Console.println(toString(surrogate(s, 2)))
  Console.println(toString(surrogate(s, 0)))
  Console.println(toString(filled()))
  Console.println(
    toString(band(-0.5f32)) + toString(band(1.5f32)) + toString(band(2.5f32)) + toString(band(0.0f32 / 0.0f32))
  )
  Console.println(toString(bandD(1.0)) + toString(bandD(1.5)))
  Console.println(toString(compound()))
  Console.println(toString(Environment.args().length))
  0
}
