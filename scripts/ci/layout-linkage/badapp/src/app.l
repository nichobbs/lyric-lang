package LayLinkBad

import Std.Core
import Std.Console
import LayLinkLib.{Box, Shown}

func main(): Unit {
  val b = Box(value = 'x')
  println(b.label())
}
