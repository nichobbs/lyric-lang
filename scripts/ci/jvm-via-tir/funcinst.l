//! funcinst.l - an instance of a generic function at a function type is named `Fn_<params>_<result>` as the former AST monomorphiser names it, and a
//! lambda with a `Unit` parameter reads it as a value-less local (docs/70 phase 4b part 13, D1262).
package FuncInstViaTirJvm

import Std.Core
import Std.Console

func pass[T](x: in T): T {
  x
}

func twice(f: in (Int) -> Int, x: in Int): Int {
  f(f(x))
}

func main(): Unit {
  val inc = pass({ n: Int -> n + 1 })
  println(toString(twice(inc, 5)))
  val say = pass({ n: Int -> println("n=" + toString(n)) })
  say(7)
  val u = { x: Unit -> 42 }
  println(toString(u(())))
  val both = pass({ a: Int, b: String -> a + b.length })
  println(toString(both(1, "abc")))
}
