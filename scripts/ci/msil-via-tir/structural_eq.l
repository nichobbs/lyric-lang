//! structural_eq.l - `==` and `!=` on tuples, sets, maps and lists of lists or doubles are structural (D172) and lower from TIR: the code generator's own
//! structural-equality instructions are spliced in with the lowering's next locals and labels (docs/70 phase 4c part 25, D1442).
package StructuralEqViaTirMsil

import Std.Collections

func pairs(a: in (Int, Int), b: in (Int, Int)): Bool {
  a == b
}

func nested(a: in List[List[Int]], b: in List[List[Int]]): Bool {
  a == b
}

func doubles(a: in List[Double], b: in List[Double]): Bool {
  a == b
}

func maps(a: in Map[String, Int], b: in Map[String, Int]): Bool {
  a != b
}

func sets(a: in Set[Int], b: in Set[Int]): Bool {
  a == b
}

func main(): Int {
  println(toString(pairs((1, 2), (1, 2))))
  println(toString(pairs((1, 2), (1, 3))))
  println(toString(nested([[1, 2], [3]], [[1, 2], [3]])))
  println(toString(nested([[1, 2], [3]], [[1, 2], [4]])))
  println(toString(doubles([1.5, 0.0], [1.5, 0.0])))
  val m1: Map[String, Int] = newMap()
  m1.add("x", 1)
  val m2: Map[String, Int] = newMap()
  m2.add("x", 1)
  println(toString(maps(m1, m2)))
  m2.add("y", 2)
  println(toString(maps(m1, m2)))
  val s1: Set[Int] = newSet()
  s1.add(3)
  s1.add(4)
  val s2: Set[Int] = newSet()
  s2.add(4)
  s2.add(3)
  println(toString(sets(s1, s2)))
  s2.add(5)
  println(toString(sets(s1, s2)))
  0
}
