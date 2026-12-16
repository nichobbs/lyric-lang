//! ulong_index_zero.l - a `ULong` index of a fixed-size array is bounds checked as the 64-bit value it is, and `T.new()` of a host value type is
//! its zero (`initobj`) (docs/70 phase 4c part 27, D1455).
package UlongIndexZeroViaTirMsil

import extern System.{TimeSpan}

type Big = ULong range 0 ..= 18446744073709551615u64

func readBig(a: in array[3, Int], i: in Big): Int {
  a[i]
}

func main(): Unit {
  val a: array[3, Int] = [1, 2, 3]
  println(toString(readBig(a, Big.from(2u64))))
  val z = TimeSpan.new()
  println(z.ToString())
  println(toString(readBig(a, Big.from(4294967297u64))))
}
