//! valuegenarray.l - an `array[N, T]` whose length is a value generic parameter, filled from a bracket literal, on
//! `--target native` (docs/70 phase 4a, D1073).  Monomorphisation gives every instance a constant length, so the
//! lowering never meets a non-constant `array` fill; this program is the proof, run by `native-via-tir-e2e.sh`.
package ValueGenArray

import Std.Core
import Std.Console as Console

func total[N: Nat](a: in array[N, Int]): Int {
  var s = 0
  for x in a {
    s = s + x
  }
  s
}

func main(): Int {
  val three: array[3, Int] = [1, 2, 3]
  val four: array[4, Int] = [10, 20, 30, 40]
  Console.println(toString(total(three)))
  Console.println(toString(total(four)))
  0
}
