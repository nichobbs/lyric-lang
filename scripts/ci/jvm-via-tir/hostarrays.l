//! hostarrays.l - host calls that take and return arrays of scalars, strings and host classes, lowered from TIR on the JVM
//! (docs/70 phase 4b, D1127): a `slice[T]` argument is copied into the typed array the host method names, a primitive array result
//! is boxed into the `slice[T]` the Lyric type is, and an `Object[]` or `String[]` crosses as it is; a host `Object` result the
//! checker instantiated at a scalar is checked and unboxed.
package Fixtures.HostArraysViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

extern type JArrays = "java.util.Arrays"

extern type JString = "java.lang.String"

extern type JCharWriter = "java.io.CharArrayWriter"

extern type JPattern = "java.util.regex.Pattern"

extern type JHashMap = "java.util.HashMap"

func intsText(xs: in slice[Int]): String {
  JArrays.toString(xs)
}

func longsText(xs: in slice[Long]): String {
  JArrays.toString(xs)
}

func widened(xs: in slice[Int], n: in Int): slice[Int] {
  JArrays.copyOf(xs, n)
}

func fromChars(cs: in slice[Char]): String {
  JString.valueOf(cs)
}

func chars(s: in String): slice[Char] {
  val w: JCharWriter = JCharWriter.new()
  w.write(s)
  w.toCharArray()
}

func pieces(s: in String, sep: in String): slice[String] {
  val p: JPattern = JPattern.compile(sep)
  p.split(s)
}

func sameInts(a: in slice[Int], b: in slice[Int]): Bool {
  JArrays.equals(a, b)
}

func nested(a: in slice[Int], b: in slice[Int]): Bool {
  JArrays.equals(JArrays.copyOf(a, 2), JArrays.copyOf(b, 2))
}

func spread(a: in slice[Int]): Int {
  val t = JArrays.copyOf(a, 3)
  t[0] + JArrays.copyOf(a, 3)[1] + JArrays.copyOf(a, 3)[2] * 10
}

func lookup(): Long {
  val m: JHashMap = JHashMap.new()
  m.put("n", 7)
  m.put("big", 9000000000)
  m.get("big")
}

func main(): Int {
  val xs = [3, 1, 2]
  Console.println(intsText(xs))
  Console.println(longsText([10, 20]))
  val w = widened(xs, 5)
  Console.println(toString(w.length))
  Console.println(intsText(w))
  Console.println(fromChars(chars("héllo")))
  Console.println(toString(chars("abc").length))
  val ps = pieces("a,b,c", ",")
  Console.println(toString(ps.length))
  Console.println(ps[2])
  Console.println(toString(sameInts(xs, [3, 1, 2])))
  Console.println(toString(sameInts(xs, w)))
  Console.println(toString(nested(xs, [3, 1, 9])))
  Console.println(toString(spread(xs)))
  Console.println(toString(lookup()))
  0
}
