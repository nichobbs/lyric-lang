//! wideindex.l - an `array[N, T]` indexed by a `Long`, `Byte`, `UInt` or `ULong`, lowered from TIR on the JVM (docs/70 phase 4b, D1129).
package Fixtures.WideIndexViaTir

import Std.Core
import Std.Console as Console

func byLong(a: in array[3, Int], i: in Long): Int {
  a[i]
}

func byByte(a: in array[3, Int], i: in Byte): Int {
  a[i]
}

func byUInt(a: in array[3, Int], i: in UInt): Int {
  a[i]
}

func byULong(a: in array[3, Int], i: in ULong): Int {
  a[i]
}

func store(a: inout array[3, Int], i: in Long): Unit {
  a[i] = 70
  a[i] += 5
}

func guarded(a: in array[3, Int], i: in Long): String {
  var res = "ok"
  try {
    res = toString(byLong(a, i))
  } catch Bug as e {
    res = "caught"
  }
  res
}

func main(): Int {
  var a: array[3, Int] = [10, 20, 30]
  Console.println(toString(byLong(a, 2)))
  Console.println(toString(byByte(a, 1.toByte())))
  Console.println(toString(byUInt(a, 0u32)))
  Console.println(toString(byULong(a, 1u64)))
  store(a, 1)
  Console.println(toString(a[1]))
  Console.println(guarded(a, 3))
  Console.println(guarded(a, -1))
  0
}
