//! refined_compound.l - compound assignment to a range-refined variable or field lowers from TIR (docs/70 phase 4c part 22, #10049): the
//! result of the operation is checked against the range before it is stored, for `Int`, `Long` and `Double` ranges; the last one leaves it.
package RefinedCompoundViaTirMsil

ref record Dial {
  var level: Int range 0 ..= 3
}

ref record Wide {
  var big: Long range 0i64 ..= 10i64
  var p: Double range 0.0 ..= 1.0
}

func bump(): Int {
  var c: Int range 0 ..= 3 = 1
  c += 2
  c
}

func dial(): Int {
  val d = Dial(level = 1)
  d.level += 1
  d.level *= 1
  d.level
}

func wide(): Unit {
  val w = Wide(big = 6i64, p = 0.25)
  w.big += 4i64
  w.p += 0.5
  println(w.big)
  println(w.p)
}

func over(k: in Int): Int {
  val d = Dial(level = 3)
  d.level += k
  d.level
}

func main(): Int {
  println(bump())
  println(dial())
  wide()
  println(over(0))
  println(over(1))
  0
}
