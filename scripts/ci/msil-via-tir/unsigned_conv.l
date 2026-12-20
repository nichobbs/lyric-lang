//! unsigned_conv.l - the unsigned chain `Byte < UInt < ULong` lowered from TIR on dotnet (docs/70 phase 4c part 10): the
//! zero-extending widenings, `toULong`, `toInt`, `Byte.toUInt` and the logical shifts of an unsigned receiver; the values are
//! past the sign bit, so a sign-extending or arithmetic lowering would show; `msil-via-tir-e2e.sh` runs it both ways.
package UnsignedConvViaTirMsil

func widen(x: in UInt): ULong {
  x
}

func viaMethod(x: in UInt): ULong {
  x.toULong()
}

func fromByte(b: in Byte): ULong {
  b.toULong()
}

func byteUInt(b: in Byte): UInt {
  b.toUInt()
}

func asInt(x: in UInt): Int {
  x.toInt()
}

func shiftRight(x: in UInt, n: in Int): UInt {
  x.shr(n)
}

func shiftLeft(x: in ULong, n: in Int): ULong {
  x.shl(n)
}

func mask(x: in UInt, y: in UInt): UInt {
  x.and(y).or(x.xor(y))
}

func main(): Int {
  val big: UInt = 3000000000u32
  println(widen(big))
  println(viaMethod(big))
  println(fromByte(200.toByte()))
  println(byteUInt(255.toByte()))
  println(asInt(big))
  println(shiftRight(big, 4))
  println(shiftLeft(1u64, 63))
  println(mask(big, 1000000000u32) == (big.or(1000000000u32)))
  0
}
