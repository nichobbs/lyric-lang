//! unitcapture.l - a `Unit` local a lambda captures stays on the AST path (docs/70 phase 4b, D1055): the TIR lowering keeps no
//! slot for a `Unit`, so the capture falls back with its reason, next to a function that lowers.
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
