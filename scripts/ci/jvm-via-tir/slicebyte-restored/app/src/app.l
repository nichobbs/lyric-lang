package SApp

import Std.Core
import SLib

func bytes3(): slice[Byte] {
  val xs: slice[Byte] = [1.toByte(), 2.toByte(), 200.toByte()]
  xs
}

func main(): Int {
  val e = echoSlice(bytes3())
  println(toString(e.length))
  println(toString(e[2].toInt()))
  println(toString(firstOf(bytes3(), 9.toByte()).toInt()))
  println(toString(growSlice(bytes3(), 5.toByte())[3].toInt()))
  val c = cellsOf(bytes3())
  println(toString(cellCount(c)))
  println(toString(cellItems(c)[2].toInt()))
  val names: slice[String] = ["a", "bc"]
  println(toString(echoSlice(names)[1].length))
  0
}
