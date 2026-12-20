//! distinctoverflow.l - a derived result outside a distinct type's range panics through `from` (D1255), alike on the AST and TIR paths.
package DistinctOverflowViaTir

import Std.Core
import Std.Console as Console

type Cents = Int range 0 ..= 1000 derives Add, Compare

func plus(a: in Cents, b: in Cents): Cents = a + b

func main(): Unit {
  Console.println(toString(plus(Cents.from(300), Cents.from(400)).value))
  Console.println(toString(plus(Cents.from(900), Cents.from(900)).value))
}
