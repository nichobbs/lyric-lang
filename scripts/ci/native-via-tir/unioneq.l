//! unioneq.l - `==` and `!=` on unions through the synthesised `<union>.eq` (docs/70 phase 4a, D892): a `String` payload
//! by its text, a float payload that is NaN equal to itself (D172), a nested union, an inline union (every payload by
//! value) and a heap union (a `String` payload).  `native-via-tir-e2e.sh` requires every function from TIR, the same
//! output as the AST path, and a clean AddressSanitizer run.
package UnionEqViaTir

import Std.Core

union Shape {
  case Rect(w: Int, h: Int)
  case Dot
}

union Label {
  case Named(text: String, shape: Shape)
  case Weight(v: Double)
  case Blank
}

func sameShape(a: in Shape, b: in Shape): Bool = a == b

func diffShape(a: in Shape, b: in Shape): Bool = a != b

func sameLabel(a: in Label, b: in Label): Bool = a == b

func main(): Unit {
  println(toString(sameShape(Rect(w = 1, h = 2), Rect(w = 1, h = 2))))
  println(toString(sameShape(Rect(w = 1, h = 2), Rect(w = 1, h = 3))))
  println(toString(diffShape(Dot, Rect(w = 0, h = 0))))
  println(toString(diffShape(Dot, Dot)))
  println(toString(sameLabel(Named(text = "a", shape = Dot), Named(text = "a", shape = Dot))))
  println(toString(sameLabel(Named(text = "a", shape = Dot), Named(text = "b", shape = Dot))))
  println(toString(sameLabel(Named(text = "a", shape = Rect(w = 1, h = 1)), Named(text = "a", shape = Dot))))
  val nan = 0.0 / 0.0
  println(toString(sameLabel(Weight(v = nan), Weight(v = nan))))
  println(toString(sameLabel(Weight(v = 1.0), Weight(v = 2.0))))
  println(toString(sameLabel(Blank, Blank)))
}
