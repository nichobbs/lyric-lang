package LaySigApp

import Std.Core
import Std.Collections
import LaySigLib

func main(): Int {
  val a = Handle(value = 3000000000u32)
  val got = Handle(value = 3000000000u32)
  println(toString(a == got))
  println(a.label() + " " + got.label())
  val hs: List[Handle[UInt]] = newList()
  hs.add(got)
  println(toString(hs.contains(a)))
  val k = Token(value = 5u32)
  println(toString(k == k) + " " + k.label())
  val w: Wrap[UInt] = One(v = 3000000000u32)
  println(toString(w == w) + " " + w.label())
  val e: Wrap[UInt] = Empty
  println(e.label())
  match w {
    case One(v) -> println(toString(v))
    case Empty -> println("?")
  }
  println(makeHandle().label() + showHandle(a) + showHandle(makeHandle()))
  println(libUse())
  0
}
