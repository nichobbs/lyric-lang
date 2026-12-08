//! string_list_builtins.l - `String.normalize`, `String.isNormalized` and `List.indexOf`/`lastIndexOf` lowered from TIR on dotnet
//! (D1244): `normalize` gives NFC, `isNormalized` tests for it, and `indexOf` answers -1 when the item is absent.
package StringListBuiltinsViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func composed(s: in String): String {
  s.normalize()
}

func isComposed(s: in String): Bool {
  s.isNormalized()
}

func firstAt(xs: in List[Int], x: in Int): Int {
  xs.indexOf(x)
}

func lastAt(xs: in List[Int], x: in Int): Int {
  xs.lastIndexOf(x)
}

func main(): Unit {
  val decomposed = "e\u{0301}"
  Console.println(toString(isComposed(decomposed)) + " " + toString(composed(decomposed).length) + " " + toString(isComposed(composed(decomposed))))
  val xs: List[Int] = newList()
  xs.add(4)
  xs.add(7)
  xs.add(4)
  Console.println(toString(firstAt(xs, 4)) + " " + toString(lastAt(xs, 4)) + " " + toString(firstAt(xs, 9)))
}
