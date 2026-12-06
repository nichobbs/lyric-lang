//! strcat.l - `String + scalar` and `default()` at a list type, lowered from TIR on dotnet (docs/70 phase 4c, D1145): `s + x` is the
//! concatenation of `s` and the text of `x` (`true`/`false` in lowercase, floating point in the invariant culture), and the
//! instance `Tir.Mono` makes of `mapGet` at a `List` value starts from the `null` `default()` leaves in a reference.
package StrCatViaTirMsil

import Std.Core
import Std.Collections

func withInt(s: in String, n: in Int): String {
  s + n
}

func withLong(s: in String, n: in Long): String {
  s + n
}

func withChar(s: in String, c: in Char): String {
  s + c
}

func withBool(s: in String, b: in Bool): String {
  s + b
}

func withDouble(s: in String, d: in Double): String {
  s + d
}

func countOf(m: in Map[String, List[String]], k: in String): Int {
  match mapGet(m, k) {
    case Some(items) -> items.count
    case None -> -1
  }
}

func main(): Int {
  println(withInt("n=", 42))
  println(withLong("l=", 9000000000))
  println(withChar("c=", 'x'))
  println(withBool("b=", true))
  println(withDouble("d=", 1.5))
  val m: Map[String, List[String]] = newMap()
  val items: List[String] = newList()
  items.add("a")
  items.add("b")
  m.add("k", items)
  println(countOf(m, "k"))
  println(countOf(m, "missing"))
  return 0
}
