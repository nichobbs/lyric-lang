//! lists.l - `List` values lowered from TIR on dotnet (docs/70 phase 4c, D968): `newList`, list literals, `add`, `count`,
//! indexing, `set`, `contains`, `removeAt` and `for` over a list, of scalars, strings and records;
//! `msil-via-tir-e2e.sh` runs it both ways.
package ListsViaTirMsil

import Std.Collections

record Item {
  id: Int
  label: String
}

func squares(n: in Int): List[Int] {
  val xs: List[Int] = newList()
  for i in 0 .. n {
    xs.add(i * i)
  }
  xs
}

func sum(xs: in List[Int]): Int {
  var t = 0
  for x in xs {
    t += x
  }
  t
}

func names(): List[String] {
  ["b", "a", "c"]
}

func joined(xs: in List[String]): String {
  var s = ""
  var i = 0
  while i < xs.count {
    s = s + xs[i]
    i += 1
  }
  s
}

func items(): List[Item] {
  val xs: List[Item] = newList()
  xs.add(Item(id = 1, label = "one"))
  xs.add(Item(id = 2, label = "two"))
  xs
}

func labels(xs: in List[Item]): String {
  var s = ""
  for it in xs {
    s = s + it.label + toString(it.id)
  }
  s
}

func edit(): List[Int] {
  val xs = squares(5)
  xs.set(0, 100)
  xs.removeAt(1)
  xs
}

func main(): Unit {
  println(sum(squares(5)))
  println(joined(names()))
  println(labels(items()))
  val e = edit()
  println(e.count)
  println(e[0])
  println(e.contains(9))
  println(e.contains(4))
}
