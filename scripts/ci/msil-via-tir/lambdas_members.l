//! lambdas_members.l - lambdas in the members of records, `impl` blocks, interfaces and protected types (docs/70 phase 4c, D1516): the typed IR
//! holds every member body, so no AST body is lowered and no `__lambda_N` method is lifted out of one; `msil-via-tir-e2e.sh` checks the
//! assembly holds none and that the lambdas still run.
package LambdasMembersViaTirMsil

import Std.Core
import Std.Console as Console

pub interface Shape {
  func area(): Int
  func scaledBy(k: in Int): Int {
    val f = { x: Int -> x * k }
    f(area())
  }
}

record Square {
  side: Int

  func twice(): Int {
    val f = { x: Int -> x + x }
    f(side)
  }
}

impl Shape for Square {
  func area(): Int {
    val sq = { x: Int -> x * x }
    sq(self.side)
  }
}

protected type Tally {
  var n: Int = 0
  entry add(k: in Int): Int {
    val bump = { x: Int -> x + k }
    n = bump(n)
    return n
  }
  func peek(k: in Int): Int {
    val f = { x: Int -> x * k }
    f(n)
  }
}

func main(): Int {
  val s = Square(side = 3)
  val t = Tally()
  val _ = t.add(2)
  Console.println(toString(s.twice()))
  Console.println(toString(s.area()))
  Console.println(toString(s.scaledBy(2)))
  Console.println(toString(t.add(5)))
  Console.println(toString(t.peek(3)))
  0
}
