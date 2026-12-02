//! app.l - the entry package of the two-package fixture of `jvm-via-tir-project-e2e.sh` (docs/70 phase 4b, D990).
package XApp

import Std.Core
import Std.Console as Console
import XLib

record Pt {
  x: Int
  y: Int
}

func firstOf(a: in Pt, b: in Pt): Pt {
  pick(a, b, true)
}

func main(): Unit {
  Console.println(toString(pick(3, 4, false)))
  Console.println(pick("a", "b", true))
  Console.println(toString(firstOf(Pt(x = 7, y = 8), Pt(x = 1, y = 2)).x))
  Console.println(toString(tag("s")))
  Console.println(toString(wrap(5)))
  Console.println(toString(plain(1)))
}
