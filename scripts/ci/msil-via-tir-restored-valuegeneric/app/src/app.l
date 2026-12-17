package VgenApp

import Std.Core
import VgenLib

func main(): Int {
  val a: array[2, Int] = [4, 5]
  val b: array[3, Int] = [1, 2, 3]
  val v2 = Vec(items = a)
  val v3 = Vec(items = b)
  println(toString(v2.total()) + " " + toString(v2.size()) + " " + toString(v2.doubled()))
  println(toString(v3.total()) + " " + toString(v3.size()) + " " + toString(v3.doubled()))
  println(toString(v3.at(2)))
  val p3: Path[3] = route3(7, 8, 9)
  println(toString(route2(1, 2).count()) + " " + toString(p3.count()))
  val f = Flag(on = true)
  println(toString(f.pick(3, 4)) + f.pick("x", "y"))
  0
}
