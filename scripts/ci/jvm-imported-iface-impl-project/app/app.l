//! app.l - the entry package of `jvm-imported-iface-impl-e2e.sh` (#9069 item 2): `impl FlagStore for Mem` names another package's
//! Lyric interface unqualified, which the JVM backend must not read as a JDK interface.
package IApp

import Std.Console as Console
import Std.Core
import IFlags

record Mem {
  n: Int
}

impl FlagStore for Mem {
  func listFlags(): slice[FlagEntry] {
    [FlagEntry(key = "a", on = true), FlagEntry(key = "b", on = false)]
  }

  func count(): Int {
    self.n
  }
}

func total(s: in FlagStore): Int {
  s.listFlags().length + s.count()
}

func main(): Unit {
  val m = Mem(n = 5)
  Console.println(toString(total(m)))
}
