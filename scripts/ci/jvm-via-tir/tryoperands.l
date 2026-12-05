//! tryoperands.l - a `try` expression as an operand ahead of which other operands wait on the stack (docs/70 phase 4b, D1128): the JVM clears
//! the stack at a handler, so the operands are bound to locals first (`Lyric.Tir.AwaitHoist.hoistProtectedBundle`).
package Fixtures.TryOperandsViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

func risky(n: in Int): Int {
  if n > 2 {
    panic("big")
  }
  n * 10
}

func collect(n: in Int): List[Int] {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(try { risky(n) } catch Bug as b { -1 })
  xs
}

func sum(a: in Int, b: in Int): Int {
  a + b
}

func viaCall(n: in Int): Int {
  sum(100, try { risky(n) } catch Bug as b { -1 })
}

func main(): Int {
  Console.println(toString(collect(1)[1]))
  Console.println(toString(collect(5)[1]))
  Console.println(toString(viaCall(1)))
  Console.println(toString(viaCall(5)))
  0
}
