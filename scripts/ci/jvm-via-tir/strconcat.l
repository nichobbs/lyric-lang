//! strconcat.l - `String + <scalar>` lowered from TIR on the JVM (docs/70 phase 4b, D1195): the operand renders as `toString` renders it
//! (an `Int`/`Long`/`Bool`, an unsigned value, a `Byte` as its unsigned value, a `Double` with no trailing `.0`), as the AST lowering has it.
package Fixtures.StrConcatViaTir

import Std.Core
import Std.Console as Console

func withInt(n: in Int): String = "n=" + n

func withLong(n: in Long): String = "l=" + n

func withBool(b: in Bool): String = "b=" + b

func withByte(b: in Byte): String = "y=" + b

func withUnsigned(u: in UInt, v: in ULong): String = "u=" + u + " v=" + v

func withDouble(d: in Double): String = "d=" + d

func chained(a: in Int, b: in Long): String = "a" + a + "b" + b + "c"

func main(): Unit {
  Console.println(withInt(-42))
  Console.println(withLong(9000000000))
  Console.println(withBool(true))
  Console.println(withByte(200.toByte()))
  Console.println(withUnsigned(3000000000u32, 18446744073709551615u64))
  Console.println(withDouble(1500.0))
  Console.println(chained(1, 2))
}
