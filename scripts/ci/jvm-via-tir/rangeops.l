//! rangeops.l - operators and compound assignments on inline range types, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1267): an
//! operand of type `Int range 0 ..= 9` is the `int` it is held as, and the result of `x += n` on a place of a range type is checked against the
//! range before it is stored.
package Fixtures.RangeOpsViaTir

import Std.Core
import Std.Console as Console

func sum(a: in Int range 0 ..= 9, b: in Int range 0 ..= 9): Int {
  a + b
}

func order(a: in Int range 0 ..= 9, b: in Int range 0 ..= 9): Bool {
  a < b
}

func bump(n: in Int): Int {
  var x: Int range 0 ..= 3 = 1
  x += n
  x
}

func main(): Int {
  Console.println(toString(sum(4, 5)))
  Console.println(toString(order(2, 7)))
  Console.println(toString(bump(1)))
  0
}
