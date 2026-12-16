//! fallbacks.l - what the TIR lowering does not cover stays on the AST path and still builds and runs the same (docs/70
//! phase 4c, D961): `==` on arrays of records that compare by identity (a `var` field: no structural equality function, D1462), a lambda and a
//! collection among functions that do lower;
//! `msil-via-tir-e2e.sh` requires the output of both builds to be equal and the census to name each fallback.
package FallbacksViaTirMsil

import Std.Collections

record Pt {
  x: Int
}

record Cell {
  var n: Int
}

func copiedCount(a: in slice[Int]): Int {
  val c = Cell(n = a[0])
  val l: array[2, Cell] = [c, c]
  val r: array[2, Cell] = [c, c]
  if l == r {
    a.length
  } else {
    0
  }
}

func valueCount(a: in slice[Int]): Int {
  val l: array[2, Pt] = [Pt(x = 1), Pt(x = a[0])]
  val r: array[2, Pt] = [Pt(x = 1), Pt(x = 7)]
  if l == r {
    a.length
  } else {
    0
  }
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
  val fixed: slice[Int] = [7, 9]
  println(copiedCount(fixed))
  println(valueCount(fixed))
  println(applyTwice({ k: Int -> k + 3 }, 1))
  val xs: List[Int] = newList()
  xs.add(2)
  xs.add(5)
  println(total(xs))
}
