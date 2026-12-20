//! sets.l - `Set[T]` lowered from TIR on dotnet (docs/70 phase 4c part 15): `newSet`, `add` (a repeated element is ignored), `contains`, `remove` and
//! `count` over scalar and string elements, as the AST lowering's erased `HashSet<object>`, and a `for` over a set.  `msil-via-tir-e2e.sh` runs it
//! both ways.
package SetsViaTirMsil

import Std.Collections

func build(): Set[Int] {
  val s: Set[Int] = newSet()
  s.add(3)
  s.add(5)
  s.add(3)
  s
}

func has(s: in Set[Int], n: in Int): Bool {
  s.contains(n)
}

func size(s: in Set[Int]): Int {
  s.count
}

func drop(s: in Set[Int], n: in Int): Bool {
  s.remove(n)
}

func names(): Int {
  val t: Set[String] = newSet()
  t.add("a")
  t.add("b")
  t.add("a")
  t.count
}

func total(s: in Set[Int]): Int {
  var sum = 0
  for x in s {
    sum = sum + x
  }
  sum
}

func main(): Int {
  val s = build()
  println(size(s))
  println(has(s, 5))
  println(has(s, 4))
  println(drop(s, 3))
  println(drop(s, 3))
  println(size(s))
  println(names())
  println(total(build()))
  return 0
}
