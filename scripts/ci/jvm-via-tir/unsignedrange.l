//! unsignedrange.l - range patterns on `UInt` and `ULong` lowered from TIR on the JVM (docs/70 phase 4b, D1054): the bounds
//! are ordered unsigned, so a value at or above 2^31 or 2^63 is in a range written with such bounds; and the identity
//! `toULong` the middle end writes on an unsigned operand.
package UnsignedRangeViaTir

import Std.Core
import Std.Console as Console

func size32(x: in UInt): String {
  match x {
    case 0 ..= 9 -> "tiny"
    case 10 ..= 3000000000 -> "low"
    case _ -> "high"
  }
}

func size64(x: in ULong): String {
  match x {
    case 0 ..= 9 -> "tiny"
    case 10 ..= 9000000000000000000 -> "low"
    case _ -> "high"
  }
}

func widen(x: in UInt): ULong {
  x.toULong()
}

func main(): Unit {
  Console.println(size32(5u32))
  Console.println(size32(2999999999u32))
  Console.println(size32(3500000000u32))
  Console.println(size64(5u64))
  Console.println(size64(8999999999999999999u64))
  Console.println(size64(18446744073709551615u64))
  Console.println(toString(widen(4000000000u32)))
}
