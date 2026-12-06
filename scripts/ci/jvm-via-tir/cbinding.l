//! cbinding.l - a call of a C function bound with `extern func`, lowered from TIR on the JVM (docs/70 phase 4b, D1131).
package Fixtures.CBindingViaTir

import Std.Core
import Std.Console as Console

@library("c")
extern func cAbs(x: Int): Int = "abs"

func absOf(x: in Int): Int {
  cAbs(x)
}

func main(): Int {
  Console.println(toString(absOf(-42)))
  0
}
