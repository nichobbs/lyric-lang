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

  func addAll(entries: in slice[FlagEntry]): Result[slice[FlagEntry], String] {
    if entries.length > 0 {
      Ok(value = entries)
    } else {
      Err(error = "empty")
    }
  }
}

func total(s: in FlagStore): Int {
  val added = match s.addAll(s.listFlags()) { case Ok(es) -> es.length; case Err(_) -> 0 }
  s.listFlags().length + s.count() + added
}

func main(): Unit {
  val m = Mem(n = 5)
  Console.println(toString(total(m)))
}
