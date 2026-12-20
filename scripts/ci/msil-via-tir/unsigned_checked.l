//! unsigned_checked.l - the `UInt` and `ULong` conversions lowered from TIR on dotnet (docs/70 phase 4c part 11): `ULong.toLong`
//! (checked, D278), `toDouble` and `toFloat` past the sign bit, `UInt.toLong`, `UInt.toDouble` and the widening `toULong`.
//! `msil-via-tir-e2e.sh` runs it both ways; the last call converts a `ULong` above `Long.MaxValue` and panics.
package UnsignedCheckedViaTirMsil

func asLong(x: in ULong): Long {
  x.toLong()
}

func asDouble(x: in ULong): Double {
  x.toDouble()
}

func uintLong(x: in UInt): Long {
  x.toLong()
}

func uintDouble(x: in UInt): Double {
  x.toDouble()
}

func main(): Int {
  val small: ULong = 5000000000u64
  println(asLong(small) == 5000000000)
  val big: ULong = 18000000000000000000u64
  println(asDouble(big) > 1.7e19)
  println(asDouble(small) == 5000000000.0)
  val u: UInt = 3000000000u32
  println(uintLong(u) == 3000000000)
  println(uintDouble(u) == 3000000000.0)
  println(u.toULong() == 3000000000u64)
  println(asLong(big))
  0
}
