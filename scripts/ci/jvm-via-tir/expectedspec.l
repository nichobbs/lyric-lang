//! expectedspec.l - two specialisations of one generic whose body calls another generic, the call's type argument fixed only by the position's
//! expected type (docs/70 phase 3c part 14): the former AST monomorphiser keeps the expected types by source span, which every specialisation of the body shares,
//! so the second specialisation took the first's (`button__Int` in `panel__String`), and the copy the typed IR instance asks for did not exist.
package Fixtures.ExpectedSpec

import Std.Core
import Std.Collections
import Std.Console as Console

union Reply[M] {
  case Accept
  case Say(msg: M)
}

func button[M](label: in String, reply: in Reply[M]): Reply[M] {
  reply
}

func panel[M](n: in Int): List[Reply[M]] {
  val xs: List[Reply[M]] = newList()
  xs.add(button("a", Accept))
  xs
}

func main(): Unit {
  val a = panel[Int](1)
  val b = panel[String](1)
  Console.println(toString(a.count + b.count))
}
