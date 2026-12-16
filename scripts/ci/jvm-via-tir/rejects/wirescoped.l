//! wirescoped.l - a `wire` the typed IR cannot lower (a `scoped` binding, #2972) is `error[J0010]` naming the wire and the reason, with a
//! non-zero exit and no jar (docs/70 phase 4b part 23, D1125).
package WireScopedRejectViaTir

import Std.Core
import Std.Console as Console

record Conn {
  id: Int
}

func mk(): Conn {
  Conn(id = 1)
}

wire W {
  scoped[Request] c: Conn = mk()
  expose c
}

func main(): Unit {
  Console.println("unreachable")
}
