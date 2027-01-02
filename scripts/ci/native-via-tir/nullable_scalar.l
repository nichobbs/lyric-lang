// A nullable value type is a boxed value or null on native (D1733, nichobbs/lyric-lang#10629).
package NullableScalar

import Std.Core
import Std.Collections

record R {
  n: Int? = default()
  b: Bool? = default()
}

func orSeven(o: in Int?): Int {
  o ?? 7
}

func absent(): Long? {
  default()
}

func main(): Int {
  val x: Int? = default()
  println(orSeven(x))
  val o: Option[Int] = x
  match o {
    case Some(v) -> println("some " + toString(v))
    case None -> println("none")
  }
  println(absent() ?? 9i64)
  println(toString(R()))
  val xs: List[Int?] = newList()
  xs.add(x)
  println(toString(xs))
  0
}
