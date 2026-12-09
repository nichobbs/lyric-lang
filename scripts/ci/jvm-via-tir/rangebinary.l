//! rangebinary.l - an operator on an operand of an inline range type stays on the AST path (docs/70 phase 4b part 14, D1267): the type checker
//! gives `c + 1` the range type of `c`, so the typed IR has no range check where it is assigned to a range-typed `var`
//! (`c = c + 1`), which the AST path checks at every assignment.  Lowering the operator from TIR would drop that check; the typed IR builder
//! must give an arithmetic result the underlying type first.  `jvm-via-tir-e2e.sh` runs it both ways.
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
