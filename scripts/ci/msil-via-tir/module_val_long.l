//! module_val_long.l - an integer literal that initialises an annotated `Long` module value is pushed at the value's width (docs/70 phase 4c part 27,
//! D1454).  Strict only: the AST lowering registers the literal at `Int` and reads the value as one (it prints 3 for the sum below).
package ModuleValLongViaTirMsil

val (small, big): (Int, Long) = (1, 2)

func main(): Unit {
  val sum: Long = big + 3000000000i64
  println(toString(sum))
  println(toString(small))
}
