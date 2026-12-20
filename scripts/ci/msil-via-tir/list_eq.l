//! list_eq.l - `==` and `!=` on two `List`s of scalars, strings and unions lowered from TIR on dotnet (docs/70 phase 4c part 17, D1319): the same
//! count and, element by element, `Object.Equals` of the boxed elements, as the AST lowering's structural collection equality (D172).
//! `msil-via-tir-e2e.sh` runs it both ways.
package ListEqViaTirMsil

import Std.Core
import Std.Collections

union Tag {
  case Plain
  case Count(n: Int)
}

func ints(a: in Int, b: in Int): List[Int] {
  val xs: List[Int] = newList()
  xs.add(a)
  xs.add(b)
  xs
}

func words(a: in String): List[String] {
  val xs: List[String] = newList()
  xs.add(a)
  xs
}

func tags(n: in Int): List[Tag] {
  val xs: List[Tag] = newList()
  xs.add(Plain)
  xs.add(Count(n = n))
  xs
}

func sameInts(a: in List[Int], b: in List[Int]): Bool {
  a == b
}

func differentWords(a: in List[String], b: in List[String]): Bool {
  a != b
}

func sameTags(a: in List[Tag], b: in List[Tag]): Bool {
  a == b
}

func main(): Int {
  println(toString(sameInts(ints(1, 2), ints(1, 2))))
  println(toString(sameInts(ints(1, 2), ints(1, 3))))
  val shorter: List[Int] = newList()
  shorter.add(1)
  println(toString(sameInts(shorter, ints(1, 2))))
  println(toString(differentWords(words("a"), words("a"))))
  println(toString(differentWords(words("a"), words("b"))))
  println(toString(sameTags(tags(2), tags(2))))
  println(toString(sameTags(tags(2), tags(3))))
  0
}
