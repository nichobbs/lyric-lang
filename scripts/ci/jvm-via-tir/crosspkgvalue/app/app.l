package Same.App

import Std.Core
import Std.Console
import Same.Lib.{box, unbox, twice}
import Same.A.Logic as A
import Same.B.Logic as B

func main(): Unit {
  val a = unbox(box(A.MsgA(n = 1)))
  val b = unbox(box(B.MsgB(s = "x")))
  val ta = twice(A.update, a)
  val tb = twice(B.update, b)
  println(toString(ta.n))
  println(tb.s)
}
