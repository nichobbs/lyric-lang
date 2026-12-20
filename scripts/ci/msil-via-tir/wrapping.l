//! wrapping.l - `.wrappingAdd`, `.wrappingSub`, `.wrappingMul` and `.wrappingNeg()` on `Byte`, `Int`, `Long`, `UInt` and `ULong` lowered from TIR on
//! dotnet (docs/70 phase 4c part 15): the plain two's complement result whatever the overflow policy, a `Byte` reduced modulo 256, and `println`
//! of a `Byte` as its unsigned value.  `msil-via-tir-e2e.sh` runs it both ways.
package WrappingViaTirMsil

func addInt(x: in Int, y: in Int): Int {
  x.wrappingAdd(y)
}

func mulLong(x: in Long, y: in Long): Long {
  x.wrappingMul(y)
}

func addByte(x: in Byte, y: in Byte): Byte {
  x.wrappingAdd(y)
}

func subByte(x: in Byte, y: in Byte): Byte {
  x.wrappingSub(y)
}

func negByte(x: in Byte): Byte {
  x.wrappingNeg()
}

func subUInt(x: in UInt, y: in UInt): UInt {
  x.wrappingSub(y)
}

func mulULong(x: in ULong, y: in ULong): ULong {
  x.wrappingMul(y)
}

func negInt(x: in Int): Int {
  x.wrappingNeg()
}

func hash(rounds: in Int): UInt {
  var h = 2166136261u32
  var i = 0
  while i < rounds {
    h = h.xor(40503u32).wrappingMul(16777619u32)
    i = i + 1
  }
  h
}

func main(): Int {
  println(addInt(2147483647, 1))
  println(mulLong(4611686018427387904, 4))
  println(addByte(200u8, 100u8))
  println(subByte(1u8, 2u8))
  println(negByte(1u8))
  println(subUInt(1u32, 2u32))
  println(mulULong(18446744073709551615u64, 2u64))
  println(negInt(-2147483648))
  println(hash(5))
  val b: Byte = 200u8
  println(b)
  return 0
}
