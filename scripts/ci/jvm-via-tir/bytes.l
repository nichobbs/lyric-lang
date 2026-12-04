//! bytes.l - `Byte` arithmetic lowered from TIR on the JVM (docs/70 phase 4b, D1102): `+`, `-`, `*`, `/`, `%` and the comparisons of
//! two unsigned values, a compound assignment to a local and to a field, and `toString`.
package Fixtures.BytesViaTir

import Std.Core
import Std.Console as Console

ref record Level {
  var value: Byte
}

func mix(a: in Byte, b: in Byte): Int {
  val sum: Byte = a + b
  val diff: Byte = a - b
  val prod: Byte = b * 2u8
  val quot: Byte = a / b
  val rem: Byte = a % b
  sum.toInt() + diff.toInt() + prod.toInt() + quot.toInt() + rem.toInt()
}

func order(a: in Byte, b: in Byte): Int {
  var r = 0
  if a > b {
    r = r + 1
  }
  if a >= b {
    r = r + 2
  }
  if a < b {
    r = r + 4
  }
  if a == 200u8 {
    r = r + 8
  }
  if a != b {
    r = r + 16
  }
  r
}

func bump(l: in Level): Byte {
  l.value += 10u8
  l.value -= 1u8
  l.value
}

func local(): Byte {
  var x: Byte = 100u8
  x += 50u8
  x *= 1u8
  x
}

func main(): Int {
  Console.println(toString(mix(200u8, 5u8)))
  Console.println(toString(order(200u8, 100u8)))
  Console.println(toString(order(3u8, 250u8)))
  val l = Level(value = 240u8)
  Console.println(toString(bump(l)))
  Console.println(toString(local()))
  Console.println(toString(250u8))
  0
}
