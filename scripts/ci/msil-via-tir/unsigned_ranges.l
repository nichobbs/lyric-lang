//! unsigned_ranges.l - range patterns over `UInt` and `ULong`, and the `Byte` widening and rendering, lowered from
//! TIR on dotnet (docs/70 phase 4c part 11).  The bounds are past the sign bit, so a signed comparison would show;
//! `msil-via-tir-e2e.sh` runs it both ways.
package UnsignedRangesViaTirMsil

func bucket(x: in UInt): Int {
  match x {
    case 0u32..=99u32 -> 1
    case 100u32..3000000000u32 -> 2
    case 3000000000u32..=4294967295u32 -> 3
    case _ -> 0
  }
}

func big(x: in ULong): Int {
  match x {
    case 0u64..=9u64 -> 1
    case 10u64..9223372036854775808u64 -> 2
    case _ -> 3
  }
}

func byteLong(b: in Byte): Long {
  b.toLong()
}

func main(): Int {
  println(bucket(5u32))
  println(bucket(100u32))
  println(bucket(3000000000u32))
  println(bucket(4294967295u32))
  println(big(5u64))
  println(big(9223372036854775807u64))
  println(big(18000000000000000000u64))
  println(byteLong(200.toByte()))
  val b: Byte = 255.toByte()
  println(toString(b))
  0
}
