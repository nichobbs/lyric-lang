//! slicebounds.l - `slice(start, end)` outside `0 <= start <= end <= length` panics from TIR on dotnet with the AST lowering's
//! message (docs/70 phase 4c, D1103); `msil-via-tir-e2e.sh` runs it both ways and compares the panic.
package SliceBoundsViaTirMsil

import Std.Core

func window(xs: in slice[Int], from: in Int, to: in Int): Int {
  val ys = xs.slice(from, to)
  ys.length
}

func main(): Unit {
  val xs: slice[Int] = [1, 2, 3, 4]
  println(window(xs, 1, 3))
  println(window(xs, 0, 4))
  println(window(xs, 3, 2))
}
