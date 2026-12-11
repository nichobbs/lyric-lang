//! generic_compound.l - compound assignment to a field of a generic record (`+=`, `-=`, `*=`, String `+=`), lowered from TIR on dotnet (docs/70 phase 4c
//! part 18, D1357); `msil-via-tir-e2e.sh` runs it both ways.
package GenericCompoundViaTirMsil

import Std.Core

ref record Cnt[T] {
  var n: Int
  var total: Long
  var label: String
  v: T
}

func bump(c: in Cnt[String]): Int {
  c.n += 5
  c.n -= 1
  c.n *= 3
  c.total += 7i64
  c.label += "!"
  c.n
}

func main(): Int {
  val c = Cnt(n = 1, total = 100i64, label = "hi", v = "s")
  println(toString(bump(c)))
  println(toString(c.total))
  println(c.label)
  val d = Cnt(n = 2, total = 0i64, label = "", v = 4)
  println(toString(bump(Cnt(n = 0, total = 0i64, label = "x", v = "t"))))
  println(toString(d.n))
  0
}
