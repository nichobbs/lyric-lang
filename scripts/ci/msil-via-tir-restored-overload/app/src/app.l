package OverApp

import Std.Core
import OverLib

func main(): Int {
  val a = pack(40)
  println(toString(a.combine()))
  println(toString(a.combine(2)))
  val s = pack("x")
  println(s.combine())
  println(s.combine("y"))
  0
}
