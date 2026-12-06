//! arrayinst.l - an instance of a generic function at an array type (`wrap[array[2, Int]]`) is found under the name the AST
//! lowering gives it (`wrap__ArrV2_Int`), so the instance and its call lower from TIR (docs/70 phase 3c, D1099).
package ArrayInstViaTirJvm

import Std.Collections

record Box[T] {
  v: T
}

func wrap[T](x: in T): Box[T] {
  Box(v = x)
}

func total[T](xs: in List[array[2, T]]): Int {
  xs.count
}

func main(): Unit {
  val a: array[2, Int] = [1, 2]
  val b: Box[array[2, Int]] = wrap(a)
  val l: List[array[2, Int]] = newList()
  l.add(a)
  println(toString(total(l)))
}
