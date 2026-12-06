//! morelower.l - a `Byte` local captured by a closure, `m[k] op= v` on a `Map`, a type-test pattern and `Std.Environment.args`, lowered from
//! TIR on the JVM (docs/70 phase 4b, D1132).
package Fixtures.MoreLowerViaTir

import Std.Core
import Std.Console as Console
import Std.Collections
import Std.Environment as Environment

record Point {
  x: Int
  y: Int
}

func makeAdder(start: in Byte): () -> Int {
  var acc: Byte = start
  val f = { -> acc = acc + 1.toByte(); acc.toInt() }
  f
}

func tally(): Int {
  val m: Map[String, Int] = newMap()
  m["a"] = 5
  m["a"] += 3
  m["a"] *= 2
  m["a"]
}

func tallyLong(): Long {
  val m: Map[String, Long] = newMap()
  m["k"] = 5000000000
  m["k"] += 7
  m["k"]
}

func typeTest(pt: in Point): Int {
  match pt {
    case p is Point -> p.x + p.y
    case _ -> -1
  }
}

func main(): Int {
  val f = makeAdder(250.toByte())
  Console.println(toString(f()))
  Console.println(toString(f()))
  Console.println(toString(tally()))
  Console.println(toString(tallyLong()))
  Console.println(toString(typeTest(Point(x = 3, y = 4))))
  Console.println(toString(Environment.args().length))
  0
}
