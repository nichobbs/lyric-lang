//! arrayagg.l - an aggregate built in a generic body from a parameter-typed value that reads a place, instantiated at an array
//! (docs/70 phase 3c, D1152, D1157, #9760): `wrap[T]` makes an `Option[T]`, `pairOf[T]` a tuple, `hold[T]` a record field and
//! `listOf[T]` a list from `x`.  Each instance at `array[2, Int]` owns a copy, so mutating the caller's source array afterwards
//! never reaches the aggregate (value semantics, docs/01).  Run by `native-via-tir-e2e.sh`, `jvm-via-tir-e2e.sh` and
//! `msil-via-tir-e2e.sh`, which require the AST path's output (all `1`).
package ArrayAggViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

record Held[T] {
  v: T
}

func wrap[T](x: in T): Option[T] {
  Some(value = x)
}

func pairOf[T](x: in T): (T, Int) {
  (x, 0)
}

func hold[T](x: in T): Held[T] {
  Held(v = x)
}

func listOf[T](x: in T): List[T] {
  val xs: List[T] = newList()
  xs.add(x)
  xs
}

func viaOption(): Int {
  var a: array[2, Int] = [1, 2]
  val o = wrap(a)
  a[0] = 9
  match o {
    case Some(v) -> v[0]
    case None -> -1
  }
}

func viaTuple(): Int {
  var a: array[2, Int] = [1, 2]
  val t = pairOf(a)
  a[0] = 9
  val (arr, _) = t
  arr[0]
}

func viaRecord(): Int {
  var a: array[2, Int] = [1, 2]
  val h = hold(a)
  a[0] = 9
  h.v[0]
}

func viaList(): Int {
  var a: array[2, Int] = [1, 2]
  val xs = listOf(a)
  a[0] = 9
  xs[0][0]
}

func main(): Unit {
  Console.println(toString(viaOption()))
  Console.println(toString(viaTuple()))
  Console.println(toString(viaRecord()))
  Console.println(toString(viaList()))
}
