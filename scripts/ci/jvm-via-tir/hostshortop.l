//! hostshortop.l - an operator on a host `short` result and an `Int` (`Short.shortValue() + 1`, `Short.parseShort(s) < 100`): the host box class widens to the
//! `Int` operand's type, as the AST lowering does (docs/70 phase 5b part 4, D1373).
package Fixtures.HostShortOpViaTir

import Std.Core
import Std.Console as Console

extern type JShort = "java.lang.Short"

func plusOne(s: in String): Int {
  val boxed: JShort = JShort.valueOf(s)
  boxed.shortValue() + 1
}

func small(s: in String): Bool = JShort.parseShort(s) < 100

func scaled(s: in String): Int = 3 * JShort.parseShort(s)

func main(): Int {
  Console.println(toString(plusOne("41")))
  Console.println(toString(small("12")))
  Console.println(toString(small("300")))
  Console.println(toString(scaled("5")))
  0
}
