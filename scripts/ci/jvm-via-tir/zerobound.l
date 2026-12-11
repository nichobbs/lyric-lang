//! zerobound.l - the zero value of an `array[257, Cell]` stays on the AST path (docs/70 phase 4b part 18, D1341): `Tir.Mono` writes out at
//! most 256 elements (the longest list literal it makes), so a longer one is the fallback of #9919 until the lowering builds it with a loop.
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

func main(): Unit {
  Console.println("big=" + toString(big()))
}
