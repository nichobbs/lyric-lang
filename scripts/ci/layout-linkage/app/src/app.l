package LayLinkApp

import Std.Core
import Std.Console
import LayLinkLib.{describe, shownOf, wrapped}

func main(): Unit {
  println(describe(3000000000u32))
  println(shownOf(18446744073709551615u64).label())
  println(wrapped(4000000000u32).label())
}
