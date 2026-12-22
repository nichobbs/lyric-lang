package LayLinkApp

import Std.Core
import Std.Console
import LayLinkLib.{Box, Wrap, describe, shownOf, wrapped}

func main(): Unit {
  println(describe(3000000000u32))
  println(shownOf(18446744073709551615u64).label())
  println(wrapped(4000000000u32).label())
  // Instances the application builds itself are the library's recorded classes, so its `impl` members are reached through them (#10288).
  val b = Box(value = 3000000000u32)
  println(b.label())
  val w: Wrap[UInt] = One(value = 4000000000u32)
  println(w.label())
  match w {
    case One(v) -> println(toString(v))
    case Empty -> println("-")
  }
  val e: Wrap[UInt] = Empty
  println(e.label())
}
