//! listops.l - compound assignment to a `List` element and `indexOf`/`lastIndexOf`, lowered from TIR on the JVM (docs/70 phase 4b,
//! D1115): the element is read, unboxed, combined with the value and stored back with `set`, for `Int`, `Long`, `Double` and `String`
//! elements and an index with a side effect.
package Fixtures.ListOpsViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func bumpInts(xs: in List[Int]): Int {
  xs[1] += 5
  xs[1] *= 3
  xs[0] -= 1
  xs[0] + xs[1]
}

func position(xs: in List[Int], v: in Int): Int {
  xs.indexOf(v)
}

func lastPosition(xs: in List[Int], v: in Int): Int {
  xs.lastIndexOf(v)
}

func suffix(xs: in List[String]): String {
  xs[0] += "b"
  xs[0] += "!"
  xs[0] + xs[1]
}

func scale(xs: in List[Double]): Double {
  xs[0] *= 2.5
  xs[0]
}

func widen(xs: in List[Long]): Long {
  xs[0] += 3
  xs[1] *= 2
  xs[0] + xs[1]
}

ref record Counter {
  var n: Int
}

func nextIndex(c: in Counter): Int {
  c.n = c.n + 1
  c.n - 1
}

// The index is evaluated once, and the right-hand side after it and before the element is read.
func sideEffects(xs: in List[Int]): Int {
  val c = Counter(n = 0)
  xs[nextIndex(c)] += 10
  xs[nextIndex(c)] += 10
  c.n * 100 + xs[0] + xs[1]
}

func main(): Int {
  val xs: List[Int] = newList()
  xs.add(4)
  xs.add(6)
  xs.add(4)
  Console.println(toString(bumpInts(xs)))
  Console.println(toString(position(xs, 4)))
  Console.println(toString(position(xs, 99)))
  Console.println(toString(lastPosition(xs, 4)))
  val ss: List[String] = newList()
  ss.add("a")
  ss.add("c")
  Console.println(suffix(ss))
  val ds: List[Double] = newList()
  ds.add(1.0)
  Console.println(toString(scale(ds)))
  val ls: List[Long] = newList()
  ls.add(5000000000)
  ls.add(7)
  Console.println(toString(widen(ls)))
  val ps: List[Int] = newList()
  ps.add(1)
  ps.add(2)
  Console.println(toString(sideEffects(ps)))
  0
}
