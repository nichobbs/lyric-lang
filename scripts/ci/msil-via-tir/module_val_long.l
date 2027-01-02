//! module_val_long.l - an integer literal that initialises an annotated `Long` module value reads at the value's width (docs/70 phase 4c part 27,
//! D1454).
package ModuleValLongViaTirMsil

val (small, big): (Int, Long) = (1, 2)

func main(): Unit {
  val sum: Long = big + 3000000000i64
  println(toString(sum))
  println(toString(small))
}
