//! hostiter.l - `for` over a host `Iterable` of any class, `toString` of a host object, `xs[i] op= v` on a `String` element of an array
//! and `box.value op= v` on a generic record's field, lowered from TIR on the JVM (docs/70 phase 4b, D1132).
package Fixtures.HostIterViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

extern type JArrayList = "java.util.ArrayList"

extern type JFile = "java.io.File"

extern type JPath = "java.nio.file.Path"

ref record Box[T] {
  var value: T
}

func joined(): String {
  val a = JArrayList.new()
  val _ = a.add("x")
  val _2 = a.add("yz")
  var res = ""
  for o in a {
    res = res + o.toString()
  }
  res
}

func parts(): String {
  val p = JFile.new("a/b/c").toPath()
  var res = ""
  for part in p {
    res = res + part.toString() + "/"
  }
  res
}

func show(): String {
  val p = JFile.new("a/b").toPath()
  toString(p)
}

func strElems(): String {
  var xs: array[2, String] = ["a", "b"]
  xs[0] += "!"
  xs[1] += "?"
  xs[0] + xs[1]
}

func boxed(): Long {
  val b: Box[Long] = Box(value = 5000000000)
  b.value += 7
  b.value *= 2
  b.value
}

func main(): Int {
  Console.println(joined())
  Console.println(parts())
  Console.println(show())
  Console.println(strElems())
  Console.println(toString(boxed()))
  0
}
