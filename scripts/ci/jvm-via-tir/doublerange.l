//! doublerange.l - inline range types over `Double` and `Float` lower from TIR (D1327): the bounds are floating (`TRefined.loF`/`hiF`), a
//! parameter is checked on entry, a binding and a compound assignment where the value is stored, and the ends are inclusive or not as the
//! source says.
package DoubleRangeViaTir

import Std.Core
import Std.Console as Console

func halve(x: in Double range 0.0 ..= 1.0): Double {
  x / 2.0
}

func scale(x: in Float range 0.0 ..= 100.0): Float {
  x * 2.0
}

func bound(x: in Double): Double {
  val r: Double range -1.5 ..= 1.5 = x
  r
}

func halfOpen(x: in Double): Double {
  val r: Double range 0.0 .. 1.0 = x
  r
}

func climb(n: in Int): Double {
  var p: Double range 0.0 ..= 1.0 = 0.0
  var i = 0
  while i < n {
    p = p + 0.25
    i = i + 1
  }
  p
}

func main(): Unit {
  Console.println(toString(halve(0.5)))
  Console.println(toString(halve(1.0)))
  val quarter: Float = 25.0
  Console.println(toString(scale(quarter)))
  Console.println(toString(bound(-1.5)))
  Console.println(toString(bound(1.25)))
  Console.println(toString(halfOpen(0.999)))
  Console.println(toString(climb(4)))
}
