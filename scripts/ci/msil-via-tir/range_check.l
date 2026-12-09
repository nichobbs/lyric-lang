//! range_check.l - a value checked against an inline `Int` range type lowers from TIR (`CvRangeCheck`, D1254): in range it is the
//! value itself, out of range the program panics with the AST path's `RangeViolated` text naming the subject and the range.
package RangeCheckViaTir

import Std.Core
import Std.Console as Console

func clampPort(n: in Int): Int {
  val p: Int range 1 ..= 65535 = n
  p
}

func below(n: in Int): Int {
  val p: Int range 0 .. 10 = n
  p + 1
}

// A comparison with a literal outside the range tests the bound and checks no operand (the AST path's behaviour).
func belowRange(n: in Int): Bool {
  val p: Int range 1 ..= 9 = n
  p <= 0
}

func main(): Unit {
  Console.println(toString(belowRange(5)))
  Console.println(toString(clampPort(8080)))
  Console.println(toString(below(9)))
  Console.println(toString(clampPort(0)))
}
