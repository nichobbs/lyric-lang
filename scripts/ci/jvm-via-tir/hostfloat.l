//! hostfloat.l - a host overload chosen from a `Float` argument (`Math.abs(x)`, `Math.round(2.6f32)`, `Math.max(x, y)`): the `float` overload is the exact fit
//! and ranks above the widening to the `double` one (docs/70 phase 5b part 4, D1374).
package Fixtures.HostFloatViaTir

import Std.Core
import Std.Console as Console

extern type JMath = "java.lang.Math"

func negated(): Float = JMath.abs(-2.5f32)

func absOf(x: in Float): Float = JMath.abs(x)

func rounded(): Int = JMath.round(2.6f32)

func widest(x: in Float, y: in Float): Float = JMath.max(x, y)

func roundedDouble(x: in Double): Long = JMath.round(x)

func main(): Int {
  Console.println(toString(negated()))
  Console.println(toString(absOf(-1.5f32)))
  Console.println(toString(rounded()))
  Console.println(toString(widest(1.5f32, 2.5f32)))
  Console.println(toString(roundedDouble(2.6)))
  0
}
