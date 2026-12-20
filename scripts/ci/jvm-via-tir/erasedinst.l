package ErasedInst

import Std.Core
import Std.Collections

func ident[A](x: in A): A = x

func pair[A](x: in A): List[A] {
  val l: List[A] = newList()
  l.add(ident(x))
  l.add(x)
  l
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
  val bi: Box[Int] = Box(v = 7)
  val bs: Box[String] = Box(v = "hi")
  val o: Other[Int] = Other(v = 3)
  println(toString(bi.echo()))
  println(bs.echo())
  println(toString(bi.twice().count))
  println(toString(o.echo()))
  0
}
