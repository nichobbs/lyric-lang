package Lay.App

import Std.Core
import Std.Console
import Lay.Lib.{Shown, describe, shownOf}

func main(): Unit {
  println(describe(3000000000u32))
  println(shownOf(18446744073709551615u64).label())
}
