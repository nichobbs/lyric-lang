//! collfallbacks.l - the collection operations the TIR lowering leaves to the AST lowering (docs/70 phase 4b, D949, D981):
//! a compound assignment to a list element, `indexOf`, and an `impl` method returning `Self`, whose descriptor differs (the call to it casts the result), a `Unit` local (a value on the AST path, D271), a `match` over a tuple, a list literal whose elements are another type than the list's, and a `Byte` in a boxed slot.  `jvm-via-tir-e2e.sh` builds it both ways and requires the same
//! output and a counted fallback with its reason for each, next to a function that does lower.
package CollFallbacksViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

func bump(xs: in List[Int]): Int {
  xs[1] += 5
  xs[1]
}

func position(xs: in List[Int], v: in Int): Int {
  xs.indexOf(v)
}

func total(xs: in List[Int]): Int {
  var t = 0
  for x in xs {
    t = t + x
  }
  t
}

record Twin {
  n: Int
}

interface Cloner {
  func dup(self: in Self): Self
}

impl Cloner for Twin {
  func dup(self: in Self): Self {
    Twin(n = self.n + 1)
  }
}

func dupN(t: in Twin): Int {
  val t2 = t.dup()
  t2.n
}

func doUnit(): Unit {
  ()
}

func afterUnitVal(): Int {
  val u = doUnit()
  val tail = 41
  tail + 1
}

func pairName(a: in Int, b: in String): String {
  match (a, b) {
    case (n, s) -> s + toString(n)
  }
}

func widened(): Long {
  val xs: List[Long] = [1, 2, 3]
  xs[0] + xs[2]
}

func byteOpt(b: in Byte): Option[Byte] {
  Some(value = b)
}

func byteBack(): Int {
  match byteOpt(200.toByte()) {
    case Some(v) -> v.toInt()
    case None -> 0
  }
}

func main(): Unit {
  val xs: List[Int] = newList()
  xs.add(4)
  xs.add(6)
  xs.add(8)
  Console.println(toString(bump(xs)))
  Console.println(toString(position(xs, 8)))
  Console.println(toString(position(xs, 99)))
  Console.println(toString(total(xs)))
  Console.println(toString(dupN(Twin(n = 41))))
  Console.println(toString(afterUnitVal()))
  Console.println(pairName(3, "x"))
  Console.println(toString(widened()))
  Console.println(toString(byteBack()))
}
