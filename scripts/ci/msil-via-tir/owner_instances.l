package OwnerInstancesFixture

import Std.Core
import Std.Collections

func ident[A](x: in A): A = x

func pair[A](x: in A): List[A] {
  val l: List[A] = newList()
  l.add(ident(x))
  l.add(x)
  l
}

record Plain {
  n: Int
  func viaIdent(self: in Plain): Int = ident(self.n)
}

record Box[T] {
  v: T
  func echo(self: in Box[T]): T = ident(self.v)
  func twice(self: in Box[T]): List[T] = pair(self.v)
}

record Other[T] {
  v: T
  func echo(self: in Other[T]): T = ident(self.v)
}

func main(): Int {
  val p: Plain = Plain(n = 41)
  println(toString(p.viaIdent()))
  val bi: Box[Int] = Box(v = 7)
  val bs: Box[String] = Box(v = "hi")
  println(toString(bi.echo()))
  println(bs.echo())
  println(toString(bi.twice().count))
  println(toString(bs.twice()[1]))
  val o: Other[String] = Other(v = "x")
  println(o.echo())
  0
}
