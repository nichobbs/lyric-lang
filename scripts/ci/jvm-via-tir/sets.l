//! sets.l - `Set` values lowered from TIR on the JVM (docs/70 phase 4b, D1087): `newSet`, `setAdd`, `setContains`, `setRemove` and
//! `setSize` of `Std.Set` at `Int` and `String` elements, as the `HashSet` the JVM backend represents a `Set[T]` as.
package Fixtures.SetsViaTir

import Std.Core
import Std.CollectionsHost
import Std.Set
import Std.Console as Console

func evens(n: in Int): Set[Int] {
  val s: Set[Int] = newSet()
  var i = 0
  while i < n {
    setAdd(s, i * 2)
    setAdd(s, i * 2)
    i = i + 1
  }
  s
}

func names(): Set[String] {
  val s: Set[String] = newSet()
  setAdd(s, "a")
  setAdd(s, "b")
  setAdd(s, "a")
  s
}

func main(): Int {
  val e = evens(4)
  Console.println(toString(setSize(e)))
  Console.println(toString(setContains(e, 6)))
  Console.println(toString(setContains(e, 5)))
  Console.println(toString(setRemove(e, 6)))
  Console.println(toString(setRemove(e, 6)))
  Console.println(toString(setSize(e)))
  val n = names()
  Console.println(toString(setSize(n)))
  Console.println(toString(setContains(n, "b")))
  0
}
