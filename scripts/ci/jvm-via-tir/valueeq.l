//! valueeq.l - `==` and `!=` of arrays and tuples are value equality through `__lyricKeyEq` (docs/70 phase 4b part 13, D1262), as the
//! AST lowering has them: element by element, a `Double` array holds `0.0` and `-0.0` equal, nested arrays compare row by row.  The
//! wrapping operators of the 32- and 64-bit integers are the plain JVM instructions.
package ValueEqViaTirJvm

import Std.Core
import Std.Console

func main(): Unit {
  val a: array[3, Int] = [1, 2, 3]
  val b: array[3, Int] = [1, 2, 3]
  var c: array[3, Int] = [1, 2, 4]
  println(toString(a == b))
  println(toString(a != c))
  val d: array[2, Double] = [0.0, 1.5]
  val e: array[2, Double] = [-0.0, 1.5]
  println(toString(d == e))
  val t1 = (1, "a")
  val t2 = (1, "a")
  println(toString(t1 == t2))
  println(toString(t1 != (2, "a")))
  val g: array[2, array[2, Int]] = [[1, 2], [3, 4]]
  val h: array[2, array[2, Int]] = [[1, 2], [3, 4]]
  println(toString(g == h))
  val m = 2147483647
  println(toString(m.wrappingAdd(1)))
  println(toString(5.wrappingSub(7)))
  println(toString(m.wrappingMul(2)))
  val u: UInt = 4294967295u32
  println(toString(u.wrappingAdd(2u32)))
}
