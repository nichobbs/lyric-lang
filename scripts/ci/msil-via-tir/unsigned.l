//! unsigned.l - `UInt` and `ULong` lowered from TIR on dotnet (docs/70 phase 4c part 10): literals past the sign bit, the unsigned
//! orderings, unsigned `/` and `%`, the bitwise operators and the checked `+`, `-` and `*` (a carry, a borrow and a product
//! past the maximum panic with D163's message).  Values are observed through comparisons, as `println` of an unsigned value is
//! not lowered yet; `msil-via-tir-e2e.sh` runs it both ways and the last call overflows.
package UnsignedViaTirMsil

func greater(x: in UInt, y: in UInt): Bool {
  x > y
}

func atMost(x: in ULong, y: in ULong): Bool {
  x <= y
}

func half(x: in UInt): UInt {
  x / 2u32
}

func rest(x: in UInt): UInt {
  x % 7u32
}

func bigHalf(x: in ULong): ULong {
  x / 2u64
}

func bits(x: in UInt, y: in UInt): UInt {
  (x & y) | (x ^ y)
}

func sum(x: in UInt, y: in UInt): UInt {
  x + y
}

func diff(x: in ULong, y: in ULong): ULong {
  x - y
}

func product(x: in ULong, y: in ULong): ULong {
  x * y
}

func main(): Int {
  val a: UInt = 3000000000u32
  val b: UInt = 1000000000u32
  println(greater(a, b))
  println(greater(b, a))
  println(a >= a)
  println(half(a) == 1500000000u32)
  println(rest(a) == 3u32)
  val big: ULong = 18000000000000000000u64
  println(atMost(big, 18446744073709551615u64))
  println(bigHalf(big) == 9000000000000000000u64)
  println(bits(a, b) == 3000000000u32 | 1000000000u32)
  println(sum(a, b) == 4000000000u32)
  println(diff(big, 1u64) == 17999999999999999999u64)
  println(product(3000000000u64, 6u64) == 18000000000u64)
  println(sum(a, 1500000000u32) == 0u32)
  0
}
