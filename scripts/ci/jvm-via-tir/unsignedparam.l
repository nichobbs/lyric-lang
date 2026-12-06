//! unsignedparam.l - an inline range parameter over `UInt` stays on the AST path (D1192): the entry check of the TIR lowering
//! compares signed, so a value at or above 2^31 would read as out of range.  `jvm-via-tir-e2e.sh` runs it both ways.
package UnsignedParamViaTir

import Std.Core
import Std.Console as Console

func widen(x: in UInt range 0 ..= 4000000000): UInt {
  x
}

func main(): Unit {
  Console.println(toString(widen(3000000000u32)))
}
