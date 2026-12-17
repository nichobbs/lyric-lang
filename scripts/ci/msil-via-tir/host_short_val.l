package HostShortVal

extern type Bc = "System.BitConverter"

extern type Cv = "System.Convert"

// Host integers Lyric has no type for are the nearest Lyric type they widen to (docs/01, extern members): an unannotated module-level
// `val` and a local read as `Int` (`Int16`, `UInt16`, `SByte`) or `Long` (`UInt32`).
val s16 = Bc.ToInt16(Bc.GetBytes(-2), 0)

val u16 = Bc.ToUInt16(Bc.GetBytes(40000), 0)

val u32 = Bc.ToUInt32(Bc.GetBytes(3000000000i64), 0)

val s8 = Cv.ToSByte(-5)

func plusOne(): Int = s16 + 1

func main(): Int {
  println(toString(plusOne()))
  println(toString(u16 + 1))
  println(toString(u32 + 1i64))
  println(toString(s8 - 1))
  val local = Bc.ToInt16(Bc.GetBytes(7), 0)
  println(toString(local * 2))
  0
}
