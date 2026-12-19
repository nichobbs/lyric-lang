package SApp

import Std.Core
import SLib

func bytes3(): slice[Byte] {
  val xs: slice[Byte] = [1.toByte(), 2.toByte(), 200.toByte()]
  xs
}

func main(): Int {
  val e = echoSlice(bytes3())
  println(toString(e.length))
  println(toString(e[2].toInt()))
  println(toString(firstOf(bytes3(), 9.toByte()).toInt()))
  println(toString(growSlice(bytes3(), 5.toByte())[3].toInt()))
  val c = cellsOf(bytes3())
  println(toString(cellCount(c)))
  println(toString(cellItems(c)[2].toInt()))
  val names: slice[String] = ["a", "bc"]
  println(toString(echoSlice(names)[1].length))
  // Every other scalar element type (D1524): a slice of it is its own primitive array in the consumer, erased inside the carried bodies.
  val ints: slice[Int] = [4, 5, 6]
  println(toString(echoSlice(ints)[1]))
  println(toString(firstOf(ints, 9)))
  println(toString(growSlice(ints, 7)[3]))
  println(toString(cellItems(cellsOf(ints))[2]))
  val longs: slice[Long] = [4i64, 9000000000i64]
  println(toString(echoSlice(longs)[1]))
  println(toString(cellCount(cellsOf(longs))))
  val doubles: slice[Double] = [1.5, 2.25]
  println(toString(firstOf(doubles, 0.5)))
  println(toString(growSlice(doubles, 3.5)[2]))
  val floats: slice[Float] = [1.5f32, 2.25f32]
  println(toString(echoSlice(floats)[1]))
  println(toString(cellItems(cellsOf(floats))[0]))
  val flags: slice[Bool] = [true, false]
  println(toString(echoSlice(flags)[0]))
  println(toString(growSlice(flags, true)[2]))
  val chars: slice[Char] = ['a', 'z']
  println(toString(firstOf(chars, 'q')))
  println(toString(cellItems(cellsOf(chars))[1]))
  val uints: slice[UInt] = [1u32, 4000000000u32]
  println(toString(echoSlice(uints)[1]))
  val ulongs: slice[ULong] = [1u64, 18446744073709551615u64]
  println(toString(growSlice(ulongs, 2u64)[1]))
  0
}
