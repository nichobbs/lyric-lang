//! generics_nested.l - instances of generic functions at an applied type argument (docs/70 phase 4b): `viewOf[Msg[Int]]`,
//! `idOf[Msg[Int]]` and `firstOf[List[String]]` are named `viewOf__Msg_Int` and so on by the AST lowering, and the TIR instances
//! are found under the same name.
package GenericsNestedViaTirJvm

import Std.Collections

record Wrap[T] {
  value: T
}

record Msg[M] {
  m: M
}

func viewOf[T](w: in Wrap[T]): T {
  w.value
}

func idOf[M](x: in M): M {
  x
}

func firstOf[T](xs: in List[T]): T {
  xs[0]
}

func main(): Unit {
  val a = viewOf(Wrap(value = Msg(m = 3)))
  val b = idOf(Msg(m = 4))
  val names: List[String] = newList()
  names.add("x")
  names.add("y")
  println(toString(a.m + b.m))
  println(firstOf(names))
}
