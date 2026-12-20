//! eq_helper.l - `a == b` written at a type parameter and instantiated at a record calls the record's `__lyric_eq_P`, which the builder synthesises and no source
//! declares: it is emitted from the typed IR beside the instances (docs/70 phase 4c part 25, D1448).
package EqHelperViaTirMsil

record P {
  x: Int
  y: Int
}

func same[T](a: in T, b: in T): Bool {
  a == b
}

func main(): Int {
  println(toString(same(P(x = 1, y = 2), P(x = 1, y = 2))))
  println(toString(same(P(x = 1, y = 2), P(x = 1, y = 3))))
  0
}
