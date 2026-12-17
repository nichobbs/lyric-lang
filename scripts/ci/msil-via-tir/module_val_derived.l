//! module_val_derived.l - module values initialised from another module value, lowered from TIR (docs/70 phase 4c, D1484): `val b: Int = a` and the
//! widened `val w: Long = a` are hoisted into `__val_init_<name>()` methods like any computed initialiser, so no initialiser stays on the AST lowering.
package Fixtures.ModuleValDerivedViaTir

import Std.Core
import Std.Console as Console

val base: Int = -2000000000

val same: Int = base

val wide: Long = base

val flag: Bool = true

val sameFlag: Bool = flag

func main(): Int {
  Console.println(toString(same))
  Console.println(toString(wide))
  Console.println(toString(sameFlag))
  0
}
