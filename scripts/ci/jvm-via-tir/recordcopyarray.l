//! recordcopyarray.l - a copy of a record with an array field, lowered from TIR on the JVM (docs/70 phase 4b, D1197): an
//! `array[N, String]` field is an `ArrayList` like a `List` is, so the declared field type decides: the array has value semantics (the
//! copy holds its own), the `List` is shared as every reference is.
package Fixtures.RecordCopyArrayViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

ref record Holder {
  var names: array[2, String] = ["", ""]
  var tags: List[String]
  var count: Int
}

func bumped(h: in Holder): Holder = h.copy(count = h.count + 1)

func run(): String {
  val tags: List[String] = newList()
  tags.add("t")
  var h = Holder(names = ["a", "b"], tags = tags, count = 0)
  val c = bumped(h)
  h.names[0] = "z"
  h.tags.add("u")
  c.names[1] = "y"
  h.names[0] + h.names[1] + "|" + c.names[0] + c.names[1] + "|" + h.tags.count.toString() + c.tags.count.toString() + "|" + c.count.toString()
}

func main(): Unit {
  Console.println(run())
}
