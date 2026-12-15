//! externprimreturns.l - `impl` members of a host interface that return primitive arrays other than `byte[]`, lowered from TIR on the JVM
//! (docs/70 phase 4b part 23, D1435): the member's slice (a boxed `Object[]`) is converted to the host's `int[]`, `long[]`, `double[]`,
//! `float[]`, `boolean[]` or `char[]` on every way out.  The AST lowering returns the `Object[]` where the interface wants the primitive array
//! and fails to verify, so this fixture is checked against the output it is specified to print, not against the AST build.
package ExternPrimReturnsViaTir

import Std.Core
import Std.Console as Console

extern type Src = "fx.Src"

@externStatic
@externTarget("fx.Reader.read")
func readAll(s: in Src): String = ()

record Fixed {
  tag: Int
}

impl Src for Fixed {
  func ints(): slice[Int] {
    if self.tag > 100 {
      return [0, 0]
    };
    [3, 4, 5]
  }

  func longs(): slice[Long] {
    [1.toLong(), 5000000000.toLong()]
  }

  func doubles(): slice[Double] {
    [2.5, 3.5]
  }

  func floats(): slice[Float] {
    [0.5.toFloat(), 1.5.toFloat()]
  }

  func bools(): slice[Bool] {
    [true, false]
  }

  func chars(): slice[Char] {
    ['o', 'k']
  }
}

func main(): Unit {
  Console.println(readAll(Fixed(tag = 1)))
}
