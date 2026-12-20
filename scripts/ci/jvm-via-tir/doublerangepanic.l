//! doublerangepanic.l - a `Double` outside its inline range panics `RangeViolated` on both lowerings, and so does a NaN, which lies in no
//! range (D1327): the check fails a value that is not `lo <= v <= hi` rather than one that is `v < lo or v > hi`.
package DoubleRangePanicViaTir

import Std.Core
import Std.Console as Console

func probability(x: in Double range 0.0 ..= 1.0): Double {
  x
}

func nan(): Double {
  val zero = 0.0
  zero / zero
}

func main(): Unit {
  Console.println(toString(probability(0.75)))
  Console.println(toString(probability(nan())))
}
