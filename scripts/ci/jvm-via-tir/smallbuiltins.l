//! smallbuiltins.l - `List.remove` by value on a `Long` element, `assert` with the default message and a `match` on a `Byte` with a range
//! above 127 (docs/70 phase 4b part 13, D1262).
package SmallBuiltinsViaTirJvm

import Std.Core
import Std.Collections
import Std.Console

func byteSize(b: in Byte): String {
  match b {
    case 200 ..= 255 -> "high"
    case 128 -> "mid"
    case _ -> "low"
  }
}

func main(): Unit {
  val xs: List[Long] = newList()
  xs.add(5i64)
  xs.add(7i64)
  xs.add(5i64)
  println(toString(xs.remove(5i64)))
  println(toString(xs.remove(9i64)))
  println(toString(xs.count))
  println(toString(xs[0]))
  assert(xs.count == 2)
  val flags: List[Bool] = newList()
  flags.add(true)
  println(toString(flags.remove(true)))
  assert(flags.count == 0, "empty")
  println(byteSize((250).toByte()))
  println(byteSize((128).toByte()))
  println(byteSize((5).toByte()))
}
