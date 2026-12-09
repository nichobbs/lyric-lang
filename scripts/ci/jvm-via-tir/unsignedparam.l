//! unsignedparam.l - an inline range over `UInt`, lowered from TIR on the JVM (D1192, docs/70 phase 4b part 14, D1265): the entry check of a
//! parameter and the check of a value compare unsigned (`Integer.compareUnsigned`).  The AST path's own entry check is signed and wrong for a
//! bound at or above 2^31 (#9786), so this fixture, which `jvm-via-tir-e2e.sh` runs both ways, stays below it.
package UnsignedParamViaTir

import Std.Core
import Std.Console as Console

func widen(x: in UInt range 0 ..= 100): UInt {
  x
}

func checked(n: in UInt): UInt {
  val r: UInt range 0 ..= 100 = n
  r
}

func main(): Unit {
  Console.println(toString(widen(5u32)))
  Console.println(toString(checked(7u32)))
}
