//! overflow.l - integer overflow panics (D163) lowered from TIR on the JVM (docs/70 phase 4b, D941): `+`, `-`, `*` and
//! unary `-` on `Int`, `Long`, `UInt` and `ULong` panic in a user package, with the AST path's message.
//! `jvm-via-tir-e2e.sh` runs it both ways.
package OverflowViaTirJvm

import Std.Core
import Std.Console as Console

func addI(a: in Int, b: in Int): String {
  var res = ""
  try {
    res = (a + b).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func mulI(a: in Int, b: in Int): String {
  var res = ""
  try {
    res = (a * b).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func subL(a: in Long, b: in Long): String {
  var res = ""
  try {
    res = (a - b).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func mulL(a: in Long, b: in Long): String {
  var res = ""
  try {
    res = (a * b).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func negI(a: in Int): String {
  var res = ""
  try {
    res = (-a).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func addU(a: in UInt, b: in UInt): String {
  var res = ""
  try {
    res = (a + b).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func subUL(a: in ULong, b: in ULong): String {
  var res = ""
  try {
    res = (a - b).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func mulU(a: in UInt, b: in UInt): String {
  var res = ""
  try {
    res = (a * b).toString()
  } catch Bug {
    res = "overflow"
  }
  res
}

func bump(a: in Int): Int {
  var x = a
  x += 1
  x
}

func main(): Unit {
  Console.println(addI(1, 2))
  Console.println(addI(2147483647, 1))
  Console.println(mulI(3, 4))
  Console.println(mulI(65536, 65536))
  Console.println(subL(5i64, 7i64))
  Console.println(subL(-9223372036854775807i64 - 1i64, 1i64))
  Console.println(mulL(1000000i64, 1000000i64))
  Console.println(mulL(9223372036854775807i64, 2i64))
  Console.println(negI(5))
  Console.println(negI(-2147483647 - 1))
  Console.println(addU(1u32, 2u32))
  Console.println(addU(4294967295u32, 1u32))
  Console.println(subUL(5u64, 2u64))
  Console.println(subUL(1u64, 2u64))
  Console.println(mulU(65535u32, 65535u32))
  Console.println(mulU(65536u32, 65536u32))
  Console.println(bump(41).toString())
  Console.println(bump(2147483647).toString())
}
