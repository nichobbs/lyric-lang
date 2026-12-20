//! array_eq.l - `==` and `!=` on arrays of strings, unions and arrays, lowered from TIR on dotnet (D1244): the elements compare pairwise,
//! a `String` and a union by `Object.Equals`, an array in turn.
package ArrayEqViaTir

import Std.Core
import Std.Console as Console

union Shade {
  case Light
  case Dark(level: Int)
}

func strs(a: in String, b: in String): Bool {
  val x: array[2, String] = ["p", a]
  val y: array[2, String] = ["p", b]
  x == y
}

func shades(l: in Int, r: in Int): Bool {
  val x: array[2, Shade] = [Shade.Light, Shade.Dark(level = l)]
  val y: array[2, Shade] = [Shade.Light, Shade.Dark(level = r)]
  x != y
}

func nested(l: in Int, r: in Int): Bool {
  val x: array[2, array[2, Int]] = [[1, 2], [3, l]]
  val y: array[2, array[2, Int]] = [[1, 2], [3, r]]
  x == y
}

func main(): Unit {
  Console.println(toString(strs("q", "q")) + " " + toString(strs("q", "r")))
  Console.println(toString(shades(1, 1)) + " " + toString(shades(1, 2)))
  Console.println(toString(nested(4, 4)) + " " + toString(nested(4, 5)))
}
