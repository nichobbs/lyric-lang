//! captureinout.l - an `inout` parameter read by a lambda, lowered from TIR on the JVM (docs/70 phase 4b part 16, D1326): the lambda holds the
//! value the place had when it was created, and the place keeps its later write.
package Fixtures.CaptureInoutViaTir

import Std.Core
import Std.Console as Console

func captureThenWrite(x: inout Int): Int {
  val g = { -> x }
  x = 5
  g()
}

func run(): Int {
  var x = 1
  val seen = captureThenWrite(x)
  seen * 10 + x
}

func main(): Unit {
  Console.println("run=" + toString(run()))
}
