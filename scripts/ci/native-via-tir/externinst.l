//! externinst.l - a generic function instantiated at an extern generic type (docs/70 phase 4a, D897): `same[List[Int]]`
//! and `same[List[String]]` take the name the AST monomorphiser gives them, so the instances, and the functions that
//! call them, lower from TIR; `==` on two lists of `Double` is the elementwise comparison. `native-via-tir-e2e.sh`
//! requires every function from TIR, the same output as the AST path, and a clean AddressSanitizer run.
package ExternInstViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func same[T](a: in T, b: in T): Bool {
  a == b
}

func differ[T](a: in T, b: in T): Bool {
  a != b
}

func ints(): Unit {
  val xs: List[Int] = newList()
  xs.add(1)
  xs.add(2)
  val ys: List[Int] = newList()
  ys.add(1)
  ys.add(2)
  val zs: List[Int] = newList()
  zs.add(1)
  println(toString(same(xs, ys)))
  println(toString(same(xs, zs)))
  println(toString(differ(xs, zs)))
}

func strings(): Unit {
  val a: List[String] = newList()
  a.add("x")
  val b: List[String] = newList()
  b.add("x")
  println(toString(same(a, b)))
}

func doubles(): Unit {
  val ds: List[Double] = newList()
  ds.add(1.5)
  val es: List[Double] = newList()
  es.add(1.5)
  println(toString(ds == es))
  es.add(2.5)
  println(toString(ds == es))
}

func slices(): Unit {
  val a: List[Int] = newList()
  a.add(1)
  val b: List[Int] = newList()
  b.add(1)
  val s1: slice[Int] = a.toArray()
  val s2: slice[Int] = b.toArray()
  println(toString(s1 == s2))
  b.add(2)
  val s3: slice[Int] = b.toArray()
  println(toString(s1 != s3))
}

func main(): Int {
  ints()
  strings()
  doubles()
  slices()
  0
}
