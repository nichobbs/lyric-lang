//! setloops.l - `for` over a `Set` lowered from TIR on the JVM (docs/70 phase 4b, D1101): the host collection's `Iterator`, with `break`
//! and `continue`, over `Int` and `String` elements.
package Fixtures.SetLoopsViaTir

import Std.Core
import Std.CollectionsHost
import Std.Set
import Std.Console as Console

func sumSet(s: in Set[Int]): Int {
  var total = 0
  for x in s {
    total = total + x
  }
  total
}

func firstBig(s: in Set[Int]): Int {
  var found = -1
  for x in s {
    if x < 10 {
      continue
    }
    found = x
    break
  }
  found
}

func joined(s: in Set[String]): Int {
  var n = 0
  for name in s {
    n = n + name.length
  }
  n
}

func main(): Int {
  val s: Set[Int] = newSet()
  setAdd(s, 3)
  setAdd(s, 4)
  setAdd(s, 20)
  Console.println(toString(sumSet(s)))
  Console.println(toString(firstBig(s)))
  val names: Set[String] = newSet()
  setAdd(names, "ab")
  setAdd(names, "cde")
  Console.println(toString(joined(names)))
  0
}
