//! structtostring.l - structural `toString` on TIR (docs/70 phase 3c, D1034): a record, a union, an enum, a list and
//! a generic record rendered through the functions the type checker synthesises (`__lyric_str_*`, D282), which the TIR
//! carries as ordinary typed functions.  Every function lowers from TIR and prints what the AST path prints;
//! `native-via-tir-e2e.sh` and `jvm-via-tir-e2e.sh` compare both.
package StructToStringViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

enum Color {
  case Red
  case Green
}

record Point { x: Int, name: String }

record Box[T] { v: T }

union Shape {
  case Circle(r: Double)
  case Pair(a: Int, b: Int)
  case Nothing
}

func render(p: in Point): String {
  "p=" + toString(p)
}

func main(): Unit {
  val p = Point(x = 1, name = "a")
  println(render(p))
  println(toString(Circle(r = 1.5)))
  println(toString(Pair(a = 1, b = 2)))
  println(toString(Nothing))
  println(toString(Green))
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  println(toString(xs))
  println(toString(Box(v = p)))
  println("c=${Red}")
}
