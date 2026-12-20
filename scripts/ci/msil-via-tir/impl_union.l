//! impl_union.l - the members of an `impl` whose target is a non-generic union, and calls of them, lowered from TIR on dotnet
//! (docs/70 phase 4c part 16, D1313), including a default method of the interface that calls the member.
//! `msil-via-tir-e2e.sh` runs it both ways.
package ImplUnionViaTirMsil

import Std.Core

union Shape {
  case Circle(r: Int)
  case Sq(s: Int)
}

interface Sized {
  func size(self: in Self): Int
  func doubled(self: in Self): Int = size() * 2
}

impl Sized for Shape {
  func size(self: in Shape): Int = match self { case Circle(r) -> r; case Sq(s) -> s * s }
}

func sizeOf(s: in Sized): Int = s.size()

func main(): Int {
  val a: Shape = Circle(r = 3)
  val b: Shape = Sq(s = 4)
  println(toString(a.size()))
  println(toString(sizeOf(b)))
  println(toString(b.doubled()))
  0
}
