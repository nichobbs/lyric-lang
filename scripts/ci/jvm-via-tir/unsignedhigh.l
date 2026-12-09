//! unsignedhigh.l - an inline range over `UInt` with bounds above 2^31, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1265).  The AST
//! path's own entry check is signed and wrong for such a bound (#9786), so `jvm-via-tir-e2e.sh` runs this one on the TIR path only and checks what
//! it prints and that the value below the range panics.
package Fixtures.UnsignedHighViaTir

import Std.Core
import Std.Console as Console

func high(x: in UInt range 3000000000 ..= 4000000000): UInt {
  x
}

func main(): Int {
  Console.println(toString(high(3500000000u32)))
  Console.println(toString(high(4000000000u32)))
  Console.println(toString(high(2999999999u32)))
  0
}
