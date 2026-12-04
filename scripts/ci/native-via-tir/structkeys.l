package StructKeys

import Std.Core
import Std.Collections
import Std.Console

union Shape {
  case Dot
  case Ring(r: Int)
  case Label(s: String)
}

record Pt {
  x: Int
  y: Int
}

func yn(b: in Bool): String = if b { "y" } else { "n" }

func main(): Int {
  // Keys that are unions, records and arrays hash and compare by D172's relation: an equal key built elsewhere finds the entry.
  val m: Map[Shape, Int] = newMap()
  m.add(Ring(r = 3), 10)
  m.add(Dot, 20)
  m.add(Label(s = "a" + "b"), 30)
  m.add(Ring(r = 3), 11)
  println(toString(m.count) + " " + toString(m[Ring(r = 3)]) + " " + yn(m.containsKey(Label(s = "ab"))) + yn(m.containsKey(Ring(r = 4))))
  val p: Map[Pt, Int] = newMap()
  p.add(Pt(x = 1, y = 2), 5)
  p.add(Pt(x = 1, y = 2), 6)
  p.add(Pt(x = 2, y = 1), 7)
  println(toString(p.count) + " " + toString(p[Pt(x = 1, y = 2)]) + " " + toString(p[Pt(x = 2, y = 1)]))
  val a: Map[array[2, Int], Int] = newMap()
  a.add([1, 2], 8)
  a.add([1, 2], 9)
  println(toString(a.count) + " " + toString(a[[1, 2]]))
  println(yn(m.remove(Dot)) + toString(m.count) + yn(m.containsKey(Dot)))
  // `==` on two maps compares size, keys and values.
  val q: Map[Int, Double] = newMap()
  q.add(1, 0.5)
  val r: Map[Int, Double] = newMap()
  r.add(1, 0.5)
  println(yn(q == r) + yn(q != r))
  0
}
