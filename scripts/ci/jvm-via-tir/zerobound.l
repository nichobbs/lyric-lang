//! zerobound.l - the zero value of an `array[257, Cell]` and of an `array[17, array[256, Cell]]` is built by a loop (docs/70 phase 4b part 19, D1370):
//! `Tir.Mono` writes out at most 256 elements of one array and 4096 in all (D1359), a longer or wider one is `arrayFill(N, zero of one element)`.
package Fixtures.ZeroBoundViaTir

import Std.Core
import Std.Console as Console

record Cell {
  n: Int
}

func big(): Int {
  var a: array[257, Cell]
  a[256] = Cell(n = 7)
  a[256].n + a[0].n
}

func wide(): Int {
  var a: array[17, array[256, Cell]]
  a[16][255] = Cell(n = 3)
  a[16][255].n + a[0][0].n
}

func main(): Unit {
  Console.println("big=" + toString(big()))
  Console.println("wide=" + toString(wide()))
}
