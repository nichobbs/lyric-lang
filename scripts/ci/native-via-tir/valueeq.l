package ValueEq

import Std.Core
import Std.Console

record Box[T] {
  v: T
}

record Pair {
  name: String
  x: Double
}

func same[T](a: in T, b: in T): Bool = a == b

func differ[T](a: in T, b: in T): Bool = a != b

func nan(): Double {
  val z = 0.0
  z / z
}

func yn(b: in Bool): String = if b { "y" } else { "n" }

func main(): Int {
  // A by-value record with a Float field compares field by field under D172: equal when == holds or both are NaN.
  println(yn(same(Box(v = 2.5), Box(v = 2.5))) + yn(same(Box(v = 2.5), Box(v = 3.5))))
  println(yn(same(Box(v = nan()), Box(v = nan()))) + yn(differ(Box(v = nan()), Box(v = 1.0))))
  println(yn(same(Box(v = 0.0), Box(v = -0.0))) + yn(differ(Box(v = 1.0), Box(v = 1.0))))
  println(yn(same(Pair(name = "a" + "b", x = 1.5), Pair(name = "ab", x = 1.5))) + yn(same(Pair(name = "a", x = 1.5), Pair(name = "b", x = 1.5))))
  0
}
