package Shared.App

import Std.Core
import Std.Console as Console
import Shared.Color
import Shared.Signal

func main(): Unit {
  Console.println(Shared.Color.color().toString())
  Console.println(Shared.Signal.signal().toString())
}
