//! hostshort.l - a host method that answers a `short` (`Short.parseShort`, `Short.shortValue`): the AST lowering widens it to an `Int`, and so does the
//! TIR lowering (docs/70 phase 5b part 4, D1372).
package Fixtures.HostShortViaTir

import Std.Core
import Std.Console as Console

extern type JShort = "java.lang.Short"

func parsed(s: in String): Int = JShort.parseShort(s)

func viaObject(s: in String): Int {
  val boxed: JShort = JShort.valueOf(s)
  val v: Int = boxed.shortValue()
  v + 1
}

func main(): Int {
  Console.println(toString(parsed("12")))
  Console.println(toString(parsed("-7")))
  Console.println(toString(viaObject("40")))
  0
}
