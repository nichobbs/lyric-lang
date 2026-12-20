//! refined_shapes.l - three refined-type shapes lower from TIR (docs/70 phase 4c part 30, #10118, #10119, #10120): an `inout` parameter of a
//! range type (every write names the parameter and is range-checked), an annotated generic record built at a range-typed instance (the
//! field types come from the declaration, and a compound assignment to its field is checked), and a `for` whose bound has a range type
//! (the bounds are read at the underlying type).  The last call leaves the range.
package RefinedShapesViaTirMsil

ref record BoxV[T] {
  var v: T
}

func writeInout(p: inout Int range 0 ..= 3, by: in Int): Unit {
  p = p + by
}

func bumpInout(p: inout Int range 0 ..= 3, by: in Int): Unit {
  p += by
}

func inoutResult(by: in Int): Int {
  var q: Int range 0 ..= 3 = 1
  writeInout(q, by)
  bumpInout(q, by)
  q
}

func boxedBump(start: in Int): Int {
  val b: BoxV[Int range 0 ..= 3] = BoxV(v = start)
  b.v += 1
  b.v
}

func rangeBoundSum(): Int {
  val lo: Int range 0 ..= 3 = 1
  val hi: Int range 0 ..= 3 = 3
  var t = 0
  for i in lo ..= 2 {
    t += i
  }
  for i in 2 ..= hi {
    t += i
  }
  for i in lo ..< hi {
    t += i
  }
  t
}

func main(): Int {
  println(inoutResult(1))
  println(boxedBump(2))
  println(rangeBoundSum())
  println(inoutResult(2))
  0
}
