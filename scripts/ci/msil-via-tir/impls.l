//! impls.l - `impl` members, calls through an interface and calls on the concrete type, lowered from TIR on dotnet
//! (docs/70 phase 4c, D970); `msil-via-tir-e2e.sh` runs it both ways.
package ImplsViaTirMsil

interface Shape {
  func area(self: in Self): Int
  func name(self: in Self): String
  func scaled(self: in Self, k: in Int): Int
}

record Square {
  side: Int
}

record Rect {
  w: Int
  h: Int
}

impl Shape for Square {
  func area(self: in Square): Int {
    self.side * self.side
  }

  func name(self: in Square): String {
    "square " + toString(self.side)
  }

  func scaled(self: in Square, k: in Int): Int {
    self.area() * k
  }
}

impl Shape for Rect {
  func area(self: in Rect): Int {
    self.w * self.h
  }

  func name(self: in Rect): String {
    "rect " + toString(self.w) + "x" + toString(self.h)
  }

  func scaled(self: in Rect, k: in Int): Int {
    self.area() * k
  }
}

func describe(s: in Shape): String {
  s.name() + " has area " + toString(s.area()) + ", scaled " + toString(s.scaled(3))
}

func sum(a: in Shape, b: in Shape): Int {
  a.area() + b.area()
}

func main(): Unit {
  val sq = Square(side = 4)
  val r = Rect(w = 2, h = 5)
  println(describe(sq))
  println(describe(r))
  println(sum(sq, r))
  println(sq.area())
  println(r.name())
}
