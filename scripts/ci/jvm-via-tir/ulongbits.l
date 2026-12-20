//! ulongbits.l - `toLong()` on a range type over `ULong` is the 64-bit pattern, and on a plain `ULong` it is checked (docs/70 phase 4b part 16,
//! D1322): the reinterpretation `Lyric.Tir.Unsigned` leaves as `ULong.toLong` lowers from TIR as the bits as they are.
package Fixtures.ULongBitsViaTir

import Std.Core
import Std.Console as Console

type HighHalf = ULong range 9223372036854775808u64 ..= 18446744073709551615u64

func bits(h: in HighHalf): Long {
  h.toLong()
}

func checked(w: in ULong): Long {
  w.toLong()
}

func main(): Unit {
  Console.println("bits=" + toString(bits(HighHalf.from(18446744073709551615u64))))
  Console.println("checked=" + toString(checked(7u64)))
}
