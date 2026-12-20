//! slices_listbacked_bounds.l - an index outside a List-backed `slice[T]` (a slice of records) panics from TIR on dotnet exactly as
//! the AST lowering's does (docs/70 phase 4c, D1133); `msil-via-tir-e2e.sh` runs it both ways and compares the panic.
package SlicesListBackedBoundsViaTirMsil

import Std.Core

record Cell {
  v: Int
}

func at(xs: in slice[Cell], i: in Int): Int {
  xs[i].v
}

func main(): Unit {
  val xs: slice[Cell] = [Cell(v = 10), Cell(v = 20)]
  println(at(xs, 0))
  println(at(xs, 1))
  println(at(xs, 2))
}
