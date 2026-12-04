//! covariant.l - covariant conversions on TIR (docs/70 phase 3c, D1037): a `List[English]` where a `List[Greeter]` is
//! declared and a recursive `Tree[English]` where a `Tree[Greeter]` is, passed through the conversion functions the type
//! checker synthesises (`__lyric_cov_*`), which the TIR carries as ordinary typed functions.  Every function lowers from
//! TIR and prints what the AST path prints; `native-via-tir-e2e.sh` and `jvm-via-tir-e2e.sh` compare both.
package CovariantViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

interface Greeter {
  func greet(self: in Self): String
}

record English {
  n: Int
}

impl Greeter for English {
  func greet(self: in English): String {
    "hello " + toString(self.n)
  }
}

union Tree[T] {
  case Leaf(v: T)
  case Node(l: Tree[T], r: Tree[T])
}

func greeters(): List[Greeter] {
  val xs: List[English] = newList()
  xs.add(English(n = 1))
  xs.add(English(n = 2))
  xs
}

func walk(t: in Tree[Greeter]): String {
  match t {
    case Leaf(v) -> v.greet()
    case Node(l, r) -> walk(l) + "," + walk(r)
  }
}

func tree(): Tree[Greeter] {
  val t: Tree[English] = Node(l = Leaf(v = English(n = 3)), r = Leaf(v = English(n = 4)))
  t
}

func main(): Unit {
  for g in greeters() {
    println(g.greet())
  }
  println(walk(tree()))
}
