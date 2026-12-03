package AliasInst

import Std.Core
import Std.Collections
import Std.Console

alias Meters = Int
alias Label = String

record Box[T] {
  v: T
}

func wrap[T](x: in T): Box[T] = Box(v = x)

func unwrap[T](b: in Box[T]): T = b.v

func firstOr[T](xs: in List[T], d: in T): T {
  if xs.count == 0 {
    d
  } else {
    xs[0]
  }
}

func main(): Int {
  val m: Meters = 5
  val b: Box[Meters] = wrap(m)
  println(toString(unwrap(b) + 1))
  val s: Label = "ab"
  val bs: Box[Label] = wrap(s)
  println(unwrap(bs) + "!")
  val xs: List[Meters] = newList()
  xs.add(7)
  println(toString(firstOr(xs, 0)))
  val o: Option[Meters] = Some(value = 9)
  match o {
    case Some(v) -> println(toString(v))
    case None -> println("none")
  }
  0
}
