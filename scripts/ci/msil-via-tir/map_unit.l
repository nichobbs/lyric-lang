//! map_unit.l - a `Map[_, Unit]` stores `null` for a `Unit` value and a read pops it (docs/70 phase 4c part 27, D1456).  Strict only: the AST lowering emits
//! an invalid program for the assignment and the read.
package MapUnitViaTirMsil

import Std.Collections

ref record Counter {
  var n: Int
}

func effect(c: in Counter): Unit {
  c.n = c.n + 1
}

func takesUnit(u: in Unit): Int = 2

func main(): Unit {
  val calls = Counter(n = 0)
  val m: Map[String, Unit] = newMap()
  m["a"] = ()
  m["b"] = effect(calls)
  println(toString(m.count))
  println(toString(calls.n))
  println(toString(takesUnit(m["a"])))
}
