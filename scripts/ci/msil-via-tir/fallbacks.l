//! fallbacks.l - what the TIR lowering does not cover stays on the AST path and still builds and runs the same (docs/70
//! phase 4c, D961): a fixed-size array parameter, a lambda and a collection among functions that do lower;
//! `msil-via-tir-e2e.sh` requires the output of both builds to be equal and the census to name each fallback.
package FallbacksViaTirMsil

import Std.Collections

func firstOf(a: in array[2, Int]): Int {
  a[0]
}

func plain(n: in Int): Int {
  n * 2
}

func applyTwice(f: (Int) -> Int, n: in Int): Int {
  f(f(n))
}

func total(xs: in List[Int]): Int {
  var t = 0
  for x in xs {
    t += x
  }
  t
}

func main(): Unit {
  println(plain(4))
  val fixed: array[2, Int] = [7, 9]
  println(firstOf(fixed))
  println(applyTwice({ k: Int -> k + 3 }, 1))
  val xs: List[Int] = newList()
  xs.add(2)
  xs.add(5)
  println(total(xs))
}
