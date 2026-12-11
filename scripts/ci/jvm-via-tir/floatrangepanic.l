//! floatrangepanic.l - a `Float` outside its inline range panics `RangeViolated` on both lowerings, and so does a NaN (D1327, D1360): the
//! `Float` form of the check `doublerangepanic.l` pins for `Double`.
package FloatRangePanicViaTir

import Std.Core
import Std.Console as Console

func probability(x: in Float range 0.0 ..= 1.0): Float {
  x
}

func nan(): Float {
  val zero: Float = 0.0
  zero / zero
}

func main(): Unit {
  val ok: Float = 0.75
  Console.println(toString(probability(ok)))
  Console.println(toString(probability(nan())))
}
