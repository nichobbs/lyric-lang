//! arrays.l - `array[N, T]` of a primitive element lowered from TIR on the JVM (docs/70 phase 4b, D1081): the typed Java array of
//! D167 (`int[]`, `double[]`, `byte[]`, ...), a literal, an element read and write, `length`, `for`, the value copy and the zero
//! value of `var a: array[N, T]`.
package Fixtures.ArraysViaTir

import Std.Core
import Std.Console as Console

func sum3(a: in array[3, Int]): Int {
  a[0] + a[1] + a[2]
}

func fill(): array[3, Int] {
  var a: array[3, Int] = [1, 2, 3]
  a[1] = 20
  a
}

func total(a: in array[3, Int]): Int {
  var t = 0
  for x in a {
    t = t + x
  }
  t + a.length
}

func zeros(): array[4, Long] {
  var z: array[4, Long]
  z[2] = 7
  z
}

func bytes(): Int {
  var b: array[2, Byte] = [200u8, 3u8]
  b[0].toInt() + b[1].toInt()
}

func independent(): Int {
  var a: array[2, Int] = [1, 2]
  var b = a
  b[0] = 99
  a[0] * 100 + b[0]
}

func main(): Unit {
  Console.println(toString(sum3(fill())))
  Console.println(toString(total(fill())))
  Console.println(toString(zeros()[2] + zeros()[0]))
  Console.println(toString(bytes()))
  Console.println(toString(independent()))
}
