//! unsigned_range.l - inline ranges over `UInt` and `ULong`, lowered from TIR (docs/70 phase 4c, D1482): the entry check of a parameter and
//! the check of a value compare unsigned, so a bound at or above 2^31 (`UInt`) or 2^63 (`ULong`) orders correctly.
package Fixtures.UnsignedRangeViaTir

import Std.Core
import Std.Console as Console

func highU(x: in UInt range 3000000000 ..= 4000000000): UInt {
  x
}

func upper(x: in ULong range 9223372036854775808u64 ..= 18446744073709551615u64): ULong {
  x
}

func checked(n: in ULong): ULong {
  val r: ULong range 5u64 ..= 9223372036854775810u64 = n
  r
}

func main(): Int {
  Console.println(toString(highU(3500000000u32)))
  Console.println(toString(upper(18446744073709551615u64)))
  Console.println(toString(checked(9223372036854775809u64)))
  Console.println(toString(highU(2999999999u32)))
  0
}
