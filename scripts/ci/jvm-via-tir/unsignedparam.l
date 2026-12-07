//! unsignedparam.l - an inline range parameter over `UInt` stays on the AST path (D1192): the entry check of the TIR lowering
//! compares signed, which is wrong for a `UInt` bound or value at or above 2^31 (the AST path's own entry check has the same defect for such bounds, #9786).  `jvm-via-tir-e2e.sh` runs it both ways.
package UnsignedParamViaTir

import Std.Core
import Std.Console as Console

func widen(x: in UInt range 0 ..= 100): UInt {
  x
}

func main(): Unit {
  Console.println(toString(widen(5u32)))
}
