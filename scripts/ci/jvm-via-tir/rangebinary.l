//! rangebinary.l - an operator on an operand of an inline range type lowers from TIR (docs/70 phase 3c part 14, D1281): the type checker gives
//! `c + 1` the range type of `c`, and the typed IR builder gives an arithmetic result the underlying type, so the range check sits where it is
//! assigned to a range-typed `var` (`c = c + 1`), as on the AST path.  Until D1281 the function stayed on the AST path (D1267).
//! `jvm-via-tir-e2e.sh` runs it both ways.
package Fixtures.RangeBinaryViaTir

import Std.Core
import Std.Console as Console

func sum(a: in Int range 0 ..= 9, b: in Int range 0 ..= 9): Int {
  a + b
}

func main(): Unit {
  Console.println(toString(sum(4, 5)))
  Console.println(toString(sum(9, 9)))
}
