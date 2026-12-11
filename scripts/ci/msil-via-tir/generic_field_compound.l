package GenericFieldCompoundFixture

record Cell[T] {
  var v: T
}

func bumpInt(c: inout Cell[Int]): Unit {
  c.v += 1
}

func scaleLong(c: inout Cell[Long]): Unit {
  c.v *= 3
}

func tag(c: inout Cell[String]): Unit {
  c.v += "!"
}

func main(): Int {
  var a = Cell(v = 1)
  var b: Cell[Long] = Cell(v = 5)
  var s = Cell(v = "hi")
  bumpInt(a)
  scaleLong(b)
  tag(s)
  println(toString(a.v))
  println(toString(b.v))
  println(s.v)
  0
}
