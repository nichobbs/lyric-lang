//! nullablestrings.l - `==` and `!=` where an operand is a `String?` lower from TIR as `java.util.Objects.equals` (D1328): a `null` equals
//! itself and no string, and two strings compare by value.
package NullableStringsViaTir

import Std.Core
import Std.Console as Console

func same(a: in String?, b: in String?): Bool {
  a == b
}

func differ(a: in String?, b: in String): Bool {
  a != b
}

func show(b: in Bool): String {
  if b { "yes" } else { "no" }
}

func main(): Unit {
  val none: String? = null
  Console.println(show(same("x", "x")))
  Console.println(show(same("x", "y")))
  Console.println(show(same(none, none)))
  Console.println(show(same(none, "x")))
  Console.println(show(differ("x", "x")))
  Console.println(show(differ(none, "x")))
}
