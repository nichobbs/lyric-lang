//! forpattern.l - a `for` over a list with a destructuring pattern, lowered from TIR on the JVM (docs/70 phase 4b,
//! D1223): the element is stored once per iteration and the pattern binds its names from it, as a destructuring `val` does.
package Fixtures.ForPatternViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func sumPairs(pairs: in List[(Int, Int)]): Int {
  var total = 0
  for (a, b) in pairs {
    total = total + a * b
  }
  total
}

func nested(items: in List[((Int, Int), Int)]): Int {
  var total = 0
  for ((a, b), c) in items {
    total = total + a + b + c
  }
  total
}

func names(pairs: in List[(String, Int)]): String {
  var acc = ""
  for (name, n) in pairs {
    acc = acc + name + toString(n)
  }
  acc
}

func skipFirst(pairs: in List[(Int, Int)]): Int {
  var total = 0
  for (a, _) in pairs {
    if a == 1 {
      continue
    }
    total = total + a
  }
  total
}

func main(): Unit {
  val pairs: List[(Int, Int)] = newList()
  pairs.add((1, 2))
  pairs.add((3, 4))
  Console.println(toString(sumPairs(pairs)))
  val items: List[((Int, Int), Int)] = newList()
  items.add(((1, 2), 3))
  items.add(((4, 5), 6))
  Console.println(toString(nested(items)))
  val ns: List[(String, Int)] = newList()
  ns.add(("a", 1))
  ns.add(("b", 2))
  Console.println(names(ns))
  Console.println(toString(skipFirst(pairs)))
}
