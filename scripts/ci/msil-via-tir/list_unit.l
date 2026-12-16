//! list_unit.l - `List[Unit]` and `Map[_, Unit]` lower from TIR: a `Unit` element is an `object` slot holding `null`, evaluated for its effects when
//! stored and popped when read (docs/70 phase 4c part 27, D1456).
package ListUnitViaTirMsil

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
  val xs: List[Unit] = newList()
  xs.add(())
  xs.add(effect(calls))
  xs.add(effect(calls))
  println(toString(xs.count))
  println(toString(calls.n))
  val first = xs[0]
  println(toString(takesUnit(first)))
  println(toString(xs[1]))
}
