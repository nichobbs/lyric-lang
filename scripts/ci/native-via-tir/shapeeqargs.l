//! shapeeqargs.l - `==` written at a type parameter and bound to a type compared part by part: a record whose argument is a tuple, a union,
//! a distinct type or an array, and a tuple or array itself (#10245).  A `Float`/`Double` inside them follows the `NaN` rule of D172.
//! The same program runs on every target.
package ShapeEqArgsViaTirNative

import Std.Core

union Shape {
  case Circle(r: Double)
  case Square(side: Int)
}

type Id = Int

record Box[T] {
  value: T
}

func same[T](a: in T, b: in T): Bool {
  a == b
}

func differ[T](a: in T, b: in T): Bool {
  a != b
}

func main(): Int {
  val nan = 0.0 / 0.0
  println(toString(same(Box(value = (1, "a")), Box(value = (1, "a")))))
  println(toString(same(Box(value = (1, "a")), Box(value = (1, "b")))))
  println(toString(differ(Box(value = (1, "a")), Box(value = (1, "a")))))
  println(toString(same(Box(value = Circle(r = 1.0)), Box(value = Circle(r = 1.0)))))
  println(toString(same(Box(value = Circle(r = nan)), Box(value = Circle(r = nan)))))
  println(toString(same(Box(value = Square(side = 1)), Box(value = Square(side = 2)))))
  println(toString(same(Box(value = Id.from(1)), Box(value = Id.from(1)))))
  println(toString(same(Box(value = Id.from(1)), Box(value = Id.from(2)))))
  val x: array[2, Int] = [1, 2]
  val y: array[2, Int] = [1, 2]
  val z: array[2, Int] = [1, 3]
  println(toString(same(Box(value = x), Box(value = y))))
  println(toString(same(Box(value = x), Box(value = z))))
  println(toString(same((1, "a"), (1, "a"))))
  println(toString(differ((1, "a"), (2, "a"))))
  println(toString(same((nan, 1), (nan, 1))))
  println(toString(Box(value = (1, "a")) == Box(value = (1, "a"))))
  println(toString((1, "a") == (1, "a")))
  0
}
