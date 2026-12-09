//! unit_params.l - `Unit` parameters and arguments lowered from TIR on dotnet (docs/70 phase 4c part 16, D1311): the AST lowering
//! passes a `Unit` as an `object` that holds null (D271), so a parameter of type `Unit` is an `object` slot, an argument for it is
//! evaluated for its effects and followed by a null, and a generic function instanced at `Unit` takes one.  The AST monomorphiser's
//! copy of `first` stays on the AST path.  `msil-via-tir-e2e.sh` runs it both ways.
package UnitParamsViaTirMsil

import Std.Core

func noteIt(u: in Unit, label: in String): Int {
  println(label)
  3
}

func relay(u: in Unit): Int {
  noteIt(u, "relayed")
}

func first[T](x: in T): Int {
  1
}

func nothing(): Unit {
  println("side")
}

func main(): Int {
  println(toString(noteIt(nothing(), "a")))
  println(toString(relay(nothing())))
  println(toString(first(nothing())))
  0
}
