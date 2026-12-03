//! overflow.l - D163's overflow panics lowered from TIR on dotnet (docs/70 phase 4c, D961): boundary values that do
//! not overflow print their result, then the last call overflows uncaught.  `msil-via-tir-e2e.sh` runs it both ways
//! and requires the same output, exit code and panic message.
package OverflowViaTirMsil

func addInts(a: in Int, b: in Int): Int {
  a + b
}

func subInts(a: in Int, b: in Int): Int {
  a - b
}

func mulInts(a: in Int, b: in Int): Int {
  a * b
}

func addLongs(a: in Long, b: in Long): Long {
  a + b
}

func subLongs(a: in Long, b: in Long): Long {
  a - b
}

func mulLongs(a: in Long, b: in Long): Long {
  a * b
}

func negInt(a: in Int): Int {
  -a
}

func main(): Unit {
  val maxInt = 2147483647
  val minInt = -2147483647 - 1
  println(addInts(maxInt - 1, 1))
  println(addInts(minInt + 1, -1))
  println(subInts(minInt + 1, 1))
  println(subInts(maxInt, 0))
  println(mulInts(46340, 46340))
  println(mulInts(minInt, 1))
  println(mulInts(-65536, 32768))
  println(negInt(maxInt))
  val maxLong = 9223372036854775807
  val minLong = -9223372036854775807 - 1
  println(addLongs(maxLong - 1, 1))
  println(subLongs(minLong + 1, 1))
  println(mulLongs(3037000499, 3037000499))
  println(mulLongs(minLong, 1))
  println(mulLongs(-1, maxLong))
  println(mulLongs(4611686018427387904, -2))
  println(mulInts(65536, 32768))
}
