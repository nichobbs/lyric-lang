//! zerorecs.l - the zero value of an `array[N, T]` of records and distinct types (a `var` with no initializer) lowers from TIR
//! (D1338): `Tir.Mono` writes the `N` zero elements as ordinary nodes under the JVM policy, each element its own record.
package ZeroRecsViaTir

import Std.Core
import Std.Console as Console

record Cell {
  x: Int
  y: Int
}

type Score = Int

func cells(): Int {
  var a: array[3, Cell]
  a[1] = Cell(x = 4, y = 5)
  a[0].x + a[1].x * 10 + a[1].y * 100 + a[2].y * 1000
}

func scores(): Int {
  var s: array[2, Score]
  s[0] = Score.from(7)
  s[0].toInt() + s[1].toInt() * 10
}

func main(): Unit {
  Console.println(toString(cells()))
  Console.println(toString(scores()))
}
