// A nullable value type has no native form yet (nichobbs/lyric-lang#10629).
package NullableScalarReject

import Std.Core

func orSeven(o: in Int?): Int {
  o ?? 7
}

func main(): Int {
  val x: Int? = default()
  println(orSeven(x))
  0
}
