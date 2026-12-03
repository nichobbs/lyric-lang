//! hosteq.l - `==` and `!=` of two host values lowered from TIR on the JVM (docs/70 phase 4b, D1082): the null-safe
//! `Objects.equals`, so two `StringBuilder`s are equal only when they are the same object and two `Integer`s when their values are.
package Fixtures.HostEqViaTir

import Std.Core
import Std.Console as Console

extern type JInteger = "java.lang.Integer"

extern type JStringBuilder = "java.lang.StringBuilder"

func sameInt(a: in Int, b: in Int): Bool {
  val x = JInteger.valueOf(a)
  val y = JInteger.valueOf(b)
  x == y
}

func differentBuilders(): Bool {
  val a = JStringBuilder.new()
  val b = JStringBuilder.new()
  a != b
}

func main(): Unit {
  Console.println(toString(sameInt(300, 300)))
  Console.println(toString(sameInt(1, 2)))
  Console.println(toString(differentBuilders()))
}
