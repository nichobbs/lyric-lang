//! arrayrows.l - the value copy of an array of arrays (docs/70 phase 4b part 13, D1262): a row is a value, so a copy of the outer array
//! holds a copy of each row, to any depth.
package ArrayRowsViaTirJvm

import Std.Core
import Std.Console

func bump(m: in array[2, array[3, Int]]): array[2, array[3, Int]] {
  var c = m
  c[1][2] = c[1][2] + 100
  c
}

func main(): Unit {
  var m: array[2, array[3, Int]] = [[1, 2, 3], [4, 5, 6]]
  var n = m
  n[0][0] = 99
  println(toString(m[0][0]))
  println(toString(n[0][0]))
  val b = bump(m)
  println(toString(m[1][2]))
  println(toString(b[1][2]))
  var cube: array[2, array[2, array[2, Int]]] = [[[1, 2], [3, 4]], [[5, 6], [7, 8]]]
  var other = cube
  other[1][1][1] = 80
  println(toString(cube[1][1][1]))
  println(toString(other[1][1][1]))
}
