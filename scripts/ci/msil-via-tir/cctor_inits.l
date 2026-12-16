//! cctor_inits.l - the initialisers of module-level values lowered from TIR (docs/70 phase 4c, D1473): a value whose initialiser is not a literal the
//! code generator folds into one `ldc` (a string or float literal, an operator, a list literal) is a call of a hoisted `__val_init_<name>()` method the
//! `.cctor` makes, so strict mode (`LYRIC_MSIL_TIR_STRICT=1`) sees it; the literals that fold are built without lowering an expression.
package CctorInitsViaTir

import Std.Core
import Std.Collections

val greeting: String = "hello"

val ratio: Double = 1.5

val small = 7

val doubled: Int = small * 2

val names: List[String] = ["a", "b"]

val flag = true

val letter: Char = 'x'

func main(): Int {
  println(greeting)
  println(toString(ratio))
  println(toString(small))
  println(toString(doubled))
  println(toString(names.count))
  println(toString(flag))
  println(toString(letter))
  0
}
