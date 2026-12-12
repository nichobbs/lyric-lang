//! host_float.l - a host overload chosen from a `Float` argument (`Math.Abs(x)`, `Math.Max(x, y)`): the `Single` overload is the exact fit and ranks above the
//! widening to the `Double` one (docs/70 phase 5b part 4, D1374).
package Fixtures.HostFloatMsilViaTir

import Std.Core
import Std.Console as Console

extern type Math = "System.Math"

func negated(): Float = Math.Abs(-2.5f32)

func absOf(x: in Float): Float = Math.Abs(x)

func widest(x: in Float, y: in Float): Float = Math.Max(x, y)

func roundedDouble(x: in Double): Double = Math.Round(x)

func main(): Int {
  Console.println(toString(negated()))
  Console.println(toString(absOf(-1.5f32)))
  Console.println(toString(widest(1.5f32, 2.5f32)))
  Console.println(toString(roundedDouble(2.6)))
  0
}
