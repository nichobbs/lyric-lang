package Impl.App

import Impl.Lib

func areaOf(sh: in Shape): Int {
  sh.area()
}

func main(): Int {
  println(toString(Sq(s = 4).area()))
  println(toString(areaOf(Sq(s = 4))))
  0
}
