//! unitparam.l - a `Unit` parameter (captured by a lambda too) and argument lowered from TIR on dotnet (docs/70 phase 3c part 14, D1284): the parameter is the `object`
//! of the AST lowering's signature (D271), nothing reads it, and the argument is evaluated for its effects and passed as `null`.
//! `msil-via-tir-e2e.sh` runs it both ways.
package UnitParamViaTir

import Std.Core
import Std.Console as Console

func takes(u: in Unit): Int {
  7
}

func note(label: in String): Unit {
  Console.println(label)
}

func twice(a: in Int, u: in Unit, b: in Int): Int {
  a + b
}

func capture(u: in Unit): (Int) -> Int {
  { n: Int -> n + takes(u) }
}

func main(): Unit {
  Console.println(toString(capture(())(1)))
  Console.println(toString(takes(())))
  Console.println(toString(takes(note("effect"))))
  Console.println(toString(twice(1, (), 2)))
}
