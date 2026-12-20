//! charops.l - `String + Char` and the checked narrowings to `Char`, lowered from TIR on the JVM (docs/70 phase 4b, D1056):
//! `s + c` appends the character, `n.toChar()` panics unless `n` is a scalar value of the BMP.
package Fixtures.CharOpsViaTir

import Std.Core
import Std.Console as Console

func tag(s: in String, c: in Char): String {
  s + c
}

func fromCode(n: in Int): Char {
  n.toChar()
}

func fromLong(n: in Long): Char {
  n.toChar()
}

func main(): Unit {
  Console.println(tag("x=", 'k'))
  Console.println(tag("", fromCode(65)))
  Console.println(toString(fromLong(66)))
}
