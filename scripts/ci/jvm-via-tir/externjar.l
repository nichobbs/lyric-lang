//! externjar.l - the members of a class from a Maven-style jar, lowered from TIR on the JVM (docs/70 phase 4b part 23, D1434):
//! `isOk` and `value` are the names of the `Result`/`Option` accessors, and on a host class they are the host's methods.
package ExternJarViaTir

import Std.Core
import Std.Console as Console

extern type Box = "fx.Box"

@externStatic
@externTarget("fx.Box.of")
func boxOf(v: in Int): Box = ()

func okOf(b: in Box): Bool {
  b.isOk()
}

func valOf(b: in Box): Int {
  b.value()
}

func twiceOf(b: in Box): Int {
  b.twice()
}

func main(): Unit {
  val b = boxOf(5)
  Console.println(toString(okOf(b)) + " " + toString(valOf(b)) + " " + toString(twiceOf(b)))
}
