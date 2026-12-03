//! app.l - the entry package of the three-package fixture of `enum-package-order-e2e.sh` (#9069 item 1): reads a sibling
//! record's field of an enum another package declares, and matches on it.
package EApp

import Std.Console as Console
import EKinds
import EModel

func label(k: in Kind): String {
  match k {
    case Alpha -> "alpha"
    case Beta -> "beta"
    case Gamma -> "gamma"
  }
}

func main(): Unit {
  val e = mk("x", Beta)
  Console.println(label(e.kind))
  Console.println(label(mk("y", Gamma).kind))
  Console.println(label(Alpha))
}
