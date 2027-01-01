//! Calls the members of restored records on their concrete types.
package RApp

import Std.Core
import Std.Console as Console
import RA
import RB

func main(): Unit {
  val p = Plain(n = 1)
  Console.println(toString(p.greet(2)))
  val k = MyKey(n = 1)
  Console.println(k.getAlgorithm())
  Console.println(toString(k.getEncoded().length))
}
