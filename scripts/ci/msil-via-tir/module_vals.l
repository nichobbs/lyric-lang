//! module_vals.l - module-level values whose initialiser is a call lower from TIR as `__val_init_<name>()` methods the
//! `.cctor` calls (docs/70 phase 4c part 19, D1346).  A value reads an earlier one, a later value reads both, a value's
//! initialiser has a side effect that must run in source order, and an unannotated value is covered too.
//! `msil-via-tir-e2e.sh` runs it both ways and requires the same output.
package ModuleValsViaTirMsil

import Std.Collections

val order: List[String] = newList()

func note(tag: in String, v: in Int): Int {
  order.add(tag)
  v
}

val first: Int = note("first", 10)
val second: Int = note("second", first + 5)
val names: List[String] = newList()
val third: Int = note("third", first + second)
val plain = note("plain", 1)

func main(): Int {
  names.add("n")
  println(toString(first) + "," + toString(second) + "," + toString(third) + "," + toString(plain))
  println(order.count)
  println(order[0] + order[1] + order[2] + order[3])
  names.count
}
