//! xgeneric.l - a generic function of another package called with concrete types, lowered from TIR on the JVM (docs/70 phase 4b,
//! D1082): `isNone` is an instance lowered in the unit, `mapGet` is the AST lowering's intrinsic (the containsKey-gated `Some` or
//! `None`), since its own body reads the map through a host call with an `out` argument.
package Fixtures.XGenericViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func check(o: in Option[String]): Bool {
  isNone(o)
}

func look(m: in Map[String, Int], k: in String): Int {
  match mapGet(m, k) {
    case Some(v) -> v
    case None -> 0 - 1
  }
}

func main(): Unit {
  val m: Map[String, Int] = newMap()
  m.add("a", 5)
  Console.println(toString(check(None)))
  Console.println(toString(look(m, "a")))
  Console.println(toString(look(m, "b")))
}
