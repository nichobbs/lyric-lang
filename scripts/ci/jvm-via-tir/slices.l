//! slices.l - `slice[T]` lowered from TIR on the JVM (docs/70 phase 4b, D991): the `Object[]` of boxed elements, a literal, an index read, `length`, `append`, `concat`, `slice`, `for`, and a slice crossing a function boundary and a record field.
package SlicesViaTirJvm

import Std.Core
import Std.Console as Console

record Bag {
  items: slice[Int]
}

func sumSlice(xs: in slice[Int]): Int {
  var total = 0
  for x in xs {
    total = total + x
  }
  total
}

func lengths(): Int {
  val xs: slice[Int] = [1, 2, 3, 4]
  xs.length
}

func readWrite(): Int {
  val xs: slice[Int] = [10, 25, 30]
  xs[0] + xs[1] + xs[2]
}

func words(): String {
  val ws: slice[String] = ["a", "b", "c"]
  var acc = ""
  for w in ws {
    acc = acc + w
  }
  acc
}

func bigs(): Long {
  val xs: slice[Long] = [5000000000, 4000000000]
  var t: Long = 0
  for x in xs {
    t = t + x
  }
  t
}

func grown(): Int {
  val xs: slice[Int] = [1, 2]
  val ys = xs.append(3)
  val zs = ys.concat([4, 5])
  zs.length * 100 + zs[4]
}

func middle(): Int {
  val xs: slice[Int] = [1, 2, 3, 4, 5]
  val ys = xs.slice(1, 4)
  ys.length * 100 + ys[0]
}

func makeBag(): Bag {
  Bag(items = [7, 8, 9])
}

func bagTotal(b: in Bag): Int {
  sumSlice(b.items)
}

func main(): Int {
  Console.println(toString(sumSlice([1, 2, 3])))
  Console.println(toString(lengths()))
  Console.println(toString(readWrite()))
  Console.println(words())
  Console.println(toString(bigs()))
  Console.println(toString(grown()))
  Console.println(toString(middle()))
  Console.println(toString(bagTotal(makeBag())))
  0
}
