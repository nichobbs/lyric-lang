//! constpatterns.l - const patterns `@NAME` in match arms, lowered from TIR on the JVM (docs/46, docs/70 phase 4b part 14, D1268): the
//! scrutinee is compared with the value of the named `val`, as with a literal.
package Fixtures.ConstPatternsViaTir

import Std.Core
import Std.Console as Console

val ZERO: Int = 0

val TWO: Int = 2

val BIG: Long = 5000000000i64

val NAME: String = "lyric"

func kind(w: in Int): String {
  match w {
    case @ZERO -> "zero"
    case @TWO -> "two"
    case _ -> "other"
  }
}

func big(n: in Long): Bool {
  match n {
    case @BIG -> true
    case _ -> false
  }
}

func named(s: in String): Int {
  match s {
    case @NAME -> 1
    case _ -> 0
  }
}

func main(): Int {
  Console.println(kind(0))
  Console.println(kind(2))
  Console.println(kind(7))
  Console.println(toString(big(5000000000i64)))
  Console.println(toString(big(1i64)))
  Console.println(toString(named("lyric")))
  Console.println(toString(named("x")))
  0
}
