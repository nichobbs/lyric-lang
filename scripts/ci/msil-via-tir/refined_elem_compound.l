package RefinedElemCompound

import Std.Collections

func at(n: in Int): Int = n

func main(): Int {
  var a: array[3, Int range 0 ..= 10] = [at(1), at(2), at(3)]
  val xs: List[Int range 0 ..= 10] = newList()
  xs.add(at(2))
  val m: Map[String, Int range 0 ..= 10] = newMap()
  m.add("k", at(1))
  a[0] += at(1)
  xs[0] *= at(3)
  m["k"] -= at(1)
  println(a[0])
  println(xs[0])
  println(m["k"])
  xs[0] += at(20)
  println("not reached")
  0
}
