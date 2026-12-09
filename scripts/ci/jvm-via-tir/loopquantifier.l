//! loopquantifier.l - a loop invariant with a quantified conjunct, lowered from TIR on the JVM (docs/70 phase 4b part 14, D1271): the
//! quantifier has no runtime meaning (docs/08 section 6.3), so the invariant is checked without it, as every other contract clause is.
package Fixtures.LoopQuantifierViaTir

import Std.Core
import Std.Console as Console

func count(n: in Int): Int {
  var i = 0
  while i < n
    invariant: i >= 0 and not (exists (k: Int) { k == i and k < 0 })
  {
    i = i + 1
  }
  i
}

func main(): Int {
  Console.println(toString(count(3)))
  0
}
