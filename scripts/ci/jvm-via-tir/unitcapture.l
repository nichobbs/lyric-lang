//! unitcapture.l - a `Unit` local a lambda captures (docs/70 phase 4b, D1055, docs/70 phase 4b part 14, D1266): the TIR lowering keeps no slot for a
//! `Unit`, so the closure carries no field for it and the body reads it as a value-less local of its own.
package Fixtures.UnitCaptureViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func note(xs: in List[String], s: in String): Unit {
  xs.add(s)
}

func viaLambda(xs: in List[String]): Int {
  val u = note(xs, "a")
  val f = { -> u }
  f()
  xs.count
}

func main(): Unit {
  val xs: List[String] = newList()
  Console.println(toString(viaLambda(xs)))
}
