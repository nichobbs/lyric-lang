//! lamreturn.l - a `return` inside a lambda widens its operand to the lambda's result type (docs/70 phase 4b part 16, D1321): `Int` to `Long`
//! in a `(Int) -> Long` lambda, as the tail value does.
package Fixtures.LamReturnViaTir

import Std.Core
import Std.Console as Console

func run(): Long {
  val early: (Int) -> Long = { n -> if n > 0 { return n }; return 0 }
  early(6) * 1000000000i64 + early(0)
}

func main(): Unit {
  Console.println(toString(run()))
}
