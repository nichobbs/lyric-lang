//! unitlocals.l - `Unit` locals lowered from TIR on the JVM (docs/70 phase 4b, D1055): a `val` or `var` of type `Unit` has no
//! slot; its initializer and each assignment run for their effects and a read leaves nothing.
package UnitLocalsViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func note(xs: in List[String], s: in String): Unit {
  xs.add(s)
}

func record(xs: in List[String]): Int {
  val first = note(xs, "a")
  var second = note(xs, "b")
  second = note(xs, "c")
  first
  xs.count
}

func main(): Unit {
  val xs: List[String] = newList()
  Console.println(xs.count.toString())
  Console.println(toString(record(xs)))
}
