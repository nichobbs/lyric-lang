//! array_elem_eq.l - `==` on arrays whose elements are maps, sets, tuples and lists, lowered from TIR on dotnet (D172, D206): the elements compare
//! by structure, never by reference.  Two maps are equal when their sizes match and every key of one is in the other with an equal value, whatever
//! the order they were filled in.
package ArrayElemEqViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func mapOf(k: in String, v: in Int): Map[String, Int] {
  val m: Map[String, Int] = newMap()
  m.add(k, v)
  m
}

func ab(): Map[String, Int] {
  val m: Map[String, Int] = newMap()
  m.add("a", 1)
  m.add("b", 2)
  m
}

func ba(): Map[String, Int] {
  val m: Map[String, Int] = newMap()
  m.add("b", 2)
  m.add("a", 1)
  m
}

func sameEntries(): Bool {
  val l: array[2, Map[String, Int]] = [ab(), mapOf("k", 1)]
  val r: array[2, Map[String, Int]] = [ba(), mapOf("k", 1)]
  l == r
}

func differInAValue(v: in Int): Bool {
  val l: array[2, Map[String, Int]] = [mapOf("k", 1), mapOf("j", 2)]
  val r: array[2, Map[String, Int]] = [mapOf("k", 1), mapOf("j", v)]
  l == r
}

func differInASize(): Bool {
  val l: array[1, Map[String, Int]] = [ab()]
  val r: array[1, Map[String, Int]] = [mapOf("a", 1)]
  l != r
}

func emptyMaps(): Bool {
  val a: Map[String, Int] = newMap()
  val b: Map[String, Int] = newMap()
  val l: array[1, Map[String, Int]] = [a]
  val r: array[1, Map[String, Int]] = [b]
  l == r
}

func lists(v: in Int): Bool {
  val a: List[Int] = [1, 2]
  val b: List[Int] = [1, v]
  val l: array[1, List[Int]] = [a]
  val r: array[1, List[Int]] = [b]
  l == r
}

func tuples(v: in Int): Bool {
  val l: array[2, (Int, String)] = [(1, "x"), (2, "y")]
  val r: array[2, (Int, String)] = [(1, "x"), (v, "y")]
  l == r
}

func setOf(a: in Int, b: in Int): Set[Int] {
  val s: Set[Int] = newSet()
  s.add(a)
  s.add(b)
  s
}

func sets(first: in Int, second: in Int): Bool {
  val l: array[1, Set[Int]] = [setOf(1, 2)]
  val r: array[1, Set[Int]] = [setOf(first, second)]
  l == r
}

func main(): Unit {
  Console.println(toString(sameEntries()))
  Console.println(toString(differInAValue(2)) + " " + toString(differInAValue(3)))
  Console.println(toString(differInASize()))
  Console.println(toString(emptyMaps()))
  Console.println(toString(lists(2)) + " " + toString(lists(3)))
  Console.println(toString(tuples(2)) + " " + toString(tuples(5)))
  Console.println(toString(sets(2, 1)) + " " + toString(sets(2, 3)))
}
