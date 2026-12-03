//! numeric.l - unsigned arithmetic and module-level `val`s lowered from TIR on the JVM (docs/70 phase 4b, D940).
//! `jvm-via-tir-e2e.sh` runs it both ways.
package NumericViaTirJvm

import Std.Core
import Std.Console as Console

val BASE: Int = 100
val GREETING: String = "hi"

func addBase(n: in Int): Int {
  n + BASE
}

func greeting(name: in String): String {
  GREETING + " " + name
}

func ucmp(a: in UInt, b: in UInt): Bool {
  a < b
}

func udiv(a: in UInt, b: in UInt): UInt {
  a / b
}

func umod(a: in UInt, b: in UInt): UInt {
  a % b
}

func ulsum(a: in ULong, b: in ULong): ULong {
  a + b
}

func ulless(a: in ULong, b: in ULong): Bool {
  a <= b
}

func minInt(): Int = -2147483648

func minLong(): Long = -9223372036854775808i64

func main(): Unit {
  Console.println(addBase(5).toString())
  Console.println(greeting("ann"))
  Console.println(ucmp(1u32, 4000000000u32).toString())
  Console.println(ucmp(4000000000u32, 1u32).toString())
  Console.println(udiv(4000000000u32, 3u32).toString())
  Console.println(umod(4000000000u32, 7u32).toString())
  Console.println(ulsum(18446744073709551614u64, 1u64).toString())
  Console.println(ulless(1u64, 18446744073709551615u64).toString())
  Console.println(4000000000u32.toString())
  Console.println(minInt().toString())
  Console.println(minLong().toString())
}
