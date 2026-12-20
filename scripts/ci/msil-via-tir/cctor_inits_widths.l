//! cctor_inits_widths.l - module-level values of the narrow and unsigned widths (`Byte`, `UInt`, `Float`) beside a `Long`, whose initialisers are hoisted
//! `__val_init_<name>()` calls the `.cctor` makes (docs/70 phase 4c, D1473; the review of #10127 asked for the widths): each reads at its own width and prints
//! as the AST lowering prints it.
package CctorInitsWidthsViaTir

import Std.Core

func pick(n: in Int): Int = n * 2

val bytes: Byte = pick(100).toByte()

val unsigned: UInt = 4000000000u32 / 2u32 + 3u32

val single: Float = 1.5f32 * 2.0f32

val big: Long = pick(1000000000).toLong() * 4

func main(): Int {
  println(toString(bytes))
  println(toString(unsigned))
  println(toString(single))
  println(toString(big))
  0
}
