//! generic_field_byref.l - a field of a generic record passed as an `inout` argument lowers from TIR (docs/70 phase 4c part 23, D1425): its address
//! is taken on the closed instance at the receiver's type arguments, and the callee's write reaches the record.
package GenericFieldByrefViaTirMsil

ref record GBox[T] {
  var v: T
}

func bump(x: inout Int): Unit {
  x = x + 1
}

func rename(s: inout String): Unit {
  s = s + "!"
}

func main(): Int {
  val a = GBox(v = 41)
  bump(a.v)
  val b = GBox(v = "hi")
  rename(b.v)
  println(toString(a.v))
  println(b.v)
  0
}
