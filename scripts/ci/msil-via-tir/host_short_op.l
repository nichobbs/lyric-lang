//! host_short_op.l - an operator on a host `short` result (`System.Int16.Parse`) and an `Int`: the host value widens to the `Int` operand's type, as the JVM's
//! `java.lang.Short` does (docs/70 phase 5b part 4, D1373, D1390).
package Fixtures.HostShortOpMsilViaTir

import Std.Core
import Std.Console as Console

extern type Int16 = "System.Int16"

func plusOne(s: in String): Int = Int16.Parse(s) + 1

func small(s: in String): Bool = Int16.Parse(s) < 100

func scaled(s: in String): Int = 3 * Int16.Parse(s)

func viaVal(s: in String): Int {
  val v = Int16.Parse(s)
  v + 1
}

func viaCall(s: in String): Int = Int16.Parse(s)

func main(): Int {
  Console.println(toString(plusOne("41")))
  Console.println(toString(small("12")))
  Console.println(toString(small("300")))
  Console.println(toString(scaled("5")))
  Console.println(toString(viaVal("41")))
  Console.println(toString(viaCall("7")))
  0
}
