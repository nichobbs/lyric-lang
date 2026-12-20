//! lists.l - `List` values lowered from TIR on the JVM (docs/70 phase 4b, D949, D986): construction, literals, `add`, `set`, `removeAt`,
//! `contains`, `count`, indexing, assignment to an index and `for` over a list, as the `ArrayList` the JVM backend represents it as.
package ListsViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

func sumList(xs: in List[Int]): Int {
  var total = 0
  for x in xs {
    total = total + x
  }
  total
}

func build(n: in Int): List[Int] {
  val xs: List[Int] = newList()
  var i = 0
  while i < n {
    xs.add(i * 2)
    i = i + 1
  }
  xs
}

func firstOr(xs: in List[Int], d: in Int): Int {
  if xs.count > 0 {
    xs[0]
  } else {
    d
  }
}

func edit(): Int {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  xs.add(3)
  xs[1] = 20
  xs.set(0, 10)
  xs.removeAt(2)
  xs.add(0, 7)
  if xs.contains(20) {
    xs[0] + xs[1] + xs.count
  } else {
    0 - 1
  }
}

func joinAll(ws: in List[String]): String {
  var s = ""
  for w in ws {
    s = s + w + ","
  }
  s
}

func names(): List[String] {
  val ws: List[String] = newList()
  ws.add("a")
  ws.add("bc")
  ws
}

func literal(): Int {
  val xs: List[Int] = [3, 4, 5]
  sumList(xs)
}

func firstChar(s: in String): Char {
  s[0]
}

func main(): Unit {
  val xs = build(5)
  Console.println(toString(xs.count))
  Console.println(toString(sumList(xs)))
  Console.println(toString(firstOr(xs, 99)))
  Console.println(toString(firstOr(newList(), 99)))
  Console.println(toString(edit()))
  Console.println(joinAll(names()))
  Console.println(toString(firstChar("xyz")))
  Console.println(toString(literal()))
}
