//! never_refined.l - a `func(): Never` value is an `Action` and a call through it ends the path (D1253); a refined `Int` read as its base
//! type (`CvUnrefine`) lowers as an `Int`, and the range check that produced it stays with the function that makes it.
package NeverRefinedViaTir

import Std.Core
import Std.Console as Console

func fail(msg: in String): Never {
  panic(msg)
}

func runOrFail(ok: in Bool, f: () -> Never): Int {
  if not ok {
    f()
  }
  7
}

func sum(a: in Int range 1 ..= 9, b: in Int range 1 ..= 9): Int {
  val x: Int = a
  val y: Int = b
  x + y
}

func main(): Unit {
  Console.println(toString(sum(3, 4)))
  Console.println(toString(runOrFail(true, { -> fail("never") })))
  Console.println(toString(runOrFail(false, { -> fail("never") })))
}
