package IfaceGenericMethodsFixture

import Std.Core

record Pt {
  x: Int
  y: Int
}

interface Mapper {
  func map[U](self: in Self, d: in U): U
  func again[U](self: in Self, d: in U): U = self.map(d)
}

record R {
  n: Int
}

impl Mapper for R {
  func map[U](self: in R, d: in U): U = d
}

func retInt(m: in Mapper): Int = m.map(5)

func retLong(m: in Mapper): Long = m.map(8_i64)

func retBool(m: in Mapper): Bool = m.map(true)

func retPt(m: in Mapper): Pt = m.map(Pt(x = 3, y = 4))

func retStr(m: in Mapper): String = m.map("s")

func retAgain(m: in Mapper): Int = m.again(11)

func main(): Int {
  val m: Mapper = R(n = 1)
  println(toString(retInt(m)))
  println(toString(retLong(m)))
  println(toString(retBool(m)))
  val p = retPt(m)
  println(toString(p.x + p.y))
  println(retStr(m))
  println(toString(retAgain(m)))
  println(toString(m.map[Int](15)))
  0
}
