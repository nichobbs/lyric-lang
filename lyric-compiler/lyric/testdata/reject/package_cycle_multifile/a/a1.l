package RingA

import Std.Console as Console
import RingB

pub func fa(): Int {
  fb() + 1
}

func main(): Unit {
  Console.println(fa().toString())
}
