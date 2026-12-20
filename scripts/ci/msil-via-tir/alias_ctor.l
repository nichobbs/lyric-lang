//! alias_ctor.l - a record constructed through an alias lowers from TIR on dotnet (docs/70 phase 4c): `alias A = R;
//! A(a = 1)` with named arguments and a default, in a single-file build; `msil-via-tir-e2e.sh` runs it.
package AliasCtorViaTirMsil

record R {
  a: Int
  b: Int = 10
}

alias A = R

func make(n: in Int): A {
  A(a = n)
}

func main(): Int {
  val r = A(a = 1)
  val s = make(5)
  val t = A(a = 2, b = 3)
  println(toString(r.a + r.b))
  println(toString(s.a + s.b))
  println(toString(t.a + t.b))
  0
}
