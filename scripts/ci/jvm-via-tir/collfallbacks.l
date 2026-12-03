//! collfallbacks.l - the collection operations the TIR lowering leaves to the AST lowering (docs/70 phase 4b, D949, D981):
//! a compound assignment to a list element, `indexOf`, and an `impl` method returning `Self`, whose descriptor differs (the call to it casts the result), a `Unit` local (a value on the AST path, D271), a `match` over a tuple, a `Byte` in a boxed slot, a range pattern on a `UInt`, an `impl` method of an interface method with `ensures:`, a `Unit` in a collection, and a lambda passed to a host member (`Thread.new`).  `jvm-via-tir-e2e.sh` builds it both ways and requires the same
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

extern type Thread = "java.lang.Thread"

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

func size32(x: in UInt): String {
  match x {
    case 0 ..= 3000000000 -> "low"
    case _ -> "high"
  }
}

interface Floorer {
  func floorAt(self: in Self, v: in Int): Int
    ensures: result >= 0
}

impl Floorer for Twin {
  func floorAt(self: in Self, v: in Int): Int {
    if v < 0 {
      0
    } else {
      v
    }
  }
}

func floored(t: in Twin, v: in Int): Int {
  t.floorAt(v)
}

func unitList(): Int {
  val xs: List[Unit] = newList()
  xs.add(())
  xs.count
}

func runThread(): Int {
  val t = Thread.new({ -> () })
  t.start()
  t.join()
  1
}

record Held[T] {
  v: T
}

// The AST path builds this literal as an `ArrayList` and keeps it in the erased field (a `match` over a tuple stays on it);
// `heldTotal`, lowered from TIR, reads the field as the slice it is (D991).
func heldFromAst(): Held[slice[Int]] {
  match (3, 4) {
    case (a, b) -> Held(v = [a, b, 5])
  }
}

func heldTotal(): Int {
  val h = heldFromAst()
  var t = 0
  for x in h.v {
    t = t + x
  }
  t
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
  Console.println(size32(3500000000u32))
  Console.println(toString(heldTotal()))
  Console.println(toString(floored(Twin(n = 1), 5)))
  Console.println(toString(unitList()))
  Console.println(toString(runThread()))
}
