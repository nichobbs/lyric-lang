//! range_check.l - a value checked against an inline `Int` range type lowers from TIR (`CvRangeCheck`, D1274): in range it is the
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

func main(): Unit {
  Console.println(toString(clampPort(8080)))
  Console.println(toString(below(9)))
  Console.println(toString(clampPort(0)))
}
