//! stdgenerics.l - the standard library's generic helpers on `Map` and `Option` (`mapGet`, `isSome`, `isNone`,
//! `unwrapOr`) lowered in place from TIR on dotnet (docs/70 phase 4c, D974); `msil-via-tir-e2e.sh` runs it both ways.
package StdGenericsViaTirMsil

import Std.Core
import Std.Collections

func lookup(m: in Map[String, Int], k: in String): Int {
  match mapGet(m, k) {
    case Some(v) -> v
    case None -> -1
  }
}

func present(m: in Map[String, Int], k: in String): Bool {
  isSome(mapGet(m, k))
}

func absent(m: in Map[String, String], k: in String): Bool {
  isNone(mapGet(m, k))
}

func valueOrNone(m: in Map[String, String], k: in String): String {
  unwrapOr(mapGet(m, k), "none")
}

func main(): Unit {
  val m: Map[String, Int] = newMap()
  m.add("a", 7)
  println(lookup(m, "a"))
  println(lookup(m, "b"))
  println(present(m, "a"))
  println(present(m, "b"))
  val n: Map[String, String] = newMap()
  n.add("x", "y")
  println(absent(n, "x"))
  println(absent(n, "q"))
  println(valueOrNone(n, "x"))
  println(valueOrNone(n, "q"))
}
