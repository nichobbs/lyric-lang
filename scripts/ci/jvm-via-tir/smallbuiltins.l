//! smallbuiltins.l - `List.remove` by value on a `Long` element and `assert` with the default message (docs/70 phase 4b part 13, D1262).
package SmallBuiltinsViaTirJvm

import Std.Core
import Std.Collections
import Std.Console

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
}
