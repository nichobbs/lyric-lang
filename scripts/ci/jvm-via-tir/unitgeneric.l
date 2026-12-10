//! unitgeneric.l - a `Unit` parameter and argument (an `Object` holding null, D271), a call of a generic method through an
//! interface, and a typed primitive array read out of a generic record's `Object` field, lowered from TIR on the JVM (D1193).
//! The `impl` of the generic method is lowered from its one erased generic member, with the `(Object)Object` descriptor the interface
//! dispatches through (D1302); the instance `apply[Int]` a call through the interface asked for is not emitted.
package UnitGenericViaTir

import Std.Core
import Std.Console as Console

interface Mapper {
  func apply[T](self: in Self, x: in T): T
}

record Id {
  n: Int
}

impl Mapper for Id {
  func apply[T](self: in Id, x: in T): T {
    x
  }
}

record Box[T] {
  v: T
}

func readBox(b: in Box[array[2, Int]]): Int {
  b.v[1]
}

func unitArg(u: in Unit): Int {
  7
}

func useIface(m: in Mapper): Int {
  m.apply(5)
}

func main(): Unit {
  val a2: array[2, Int] = [4, 5]
  val b = Box(v = a2)
  Console.println(toString(readBox(b)))
  Console.println(toString(unitArg(())))
  Console.println(toString(useIface(Id(n = 1))))
}
