//! builtinconv.l - the numeric conversion methods, the `Option[Int]` string search and the `slice`/`array` conversions, lowered from TIR on
//! the JVM (docs/70 phase 4b, D1129): the same values the AST lowering computes.
package Fixtures.BuiltinConvViaTir

import Std.Core
import Std.Console as Console
import Std.Collections
import Std.String

func conv(c: in Char, b: in Byte, l: in Long, d: in Double): Int {
  val x = c.toInt() + b.toInt() + l.toByte().toInt() + d.toByte().toInt()
  val y = b.toLong() + c.toLong() + (b.toDouble() + c.toDouble() + b.toFloat().toDouble()).toLong()
  x + y.toInt()
}

func idx(s: in String, t: in String): Int {
  var n = 0
  match s.indexOf(t) {
    case Some(i) -> {
      n = n + i
    }
    case None -> {
      n = n - 1
    }
  }
  match s.lastIndexOf(t) {
    case Some(i) -> {
      n = n + i
    }
    case None -> {
      n = n - 1
    }
  }
  n
}

func arrs(xs: in List[Int]): Int {
  val a: slice[Int] = xs.toArray()
  a.length
}

func toSl(a: in array[3, Int], b: in array[2, String]): Int {
  val s = a.toSlice()
  val t = b.toSlice()
  val u: slice[Int] = s.toArray()
  s.length + t.length + u[1]
}

func main(): Int {
  val a: array[3, Int] = [4, 5, 6]
  val b: array[2, String] = ["x", "y"]
  Console.println(toString(toSl(a, b)))
  Console.println(toString(conv('a', 200.toByte(), 300, 7.9)))
  Console.println(toString(idx("hello world", "o")))
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  Console.println(toString(arrs(xs)))
  0
}
