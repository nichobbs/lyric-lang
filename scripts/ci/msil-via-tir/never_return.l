//! never_return.l - `return match ... { every arm returns }`, the body `@derive(Hash)` writes for a union, has type `Never` and lowers from TIR
//! (docs/70 phase 4c part 27, D1454).
package NeverReturnViaTirMsil

@derive(Equals)
@derive(Hash)
union Shape {
  case Circle(r: Int)
  case Rect(w: Int, h: Int)
  case Empty
}

func main(): Unit {
  println(toString(Circle(r = 3).hash() == Circle(r = 3).hash()))
  println(toString(Circle(r = 3).hash() != Rect(w = 3, h = 3).hash()))
  println(toString(Empty.hash()))
}
