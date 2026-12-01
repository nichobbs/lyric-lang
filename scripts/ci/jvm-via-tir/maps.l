//! maps.l - `Map` values lowered from TIR on the JVM (docs/70 phase 4b, D981): construction, `add`, `containsKey`,
//! `remove` (true when the key was present), `count`, indexing and assignment to an index, as the `HashMap` the JVM backend
//! represents it as.
package MapsViaTirJvm

import Std.Core
import Std.Collections
import Std.Console as Console

func scores(): Map[String, Int] {
  val m: Map[String, Int] = newMap()
  m.add("a", 1)
  m.add("b", 2)
  m["c"] = 30
  m["a"] = 10
  m
}

func lookup(m: in Map[String, Int], k: in String): Int {
  if m.containsKey(k) {
    m[k]
  } else {
    0 - 1
  }
}

func prune(m: in Map[String, Int]): Int {
  var removed = 0
  if m.remove("b") {
    removed = removed + 1
  }
  if m.remove("zzz") {
    removed = removed + 100
  }
  removed + m.count * 1000
}

func ids(): Map[Int, String] {
  val m: Map[Int, String] = newMap()
  m.add(7, "seven")
  m[8] = "eight"
  m
}

func main(): Unit {
  val m = scores()
  Console.println(toString(m.count))
  Console.println(toString(lookup(m, "a")))
  Console.println(toString(lookup(m, "c")))
  Console.println(toString(lookup(m, "zz")))
  Console.println(toString(prune(m)))
  val t = ids()
  Console.println(t[7] + t[8])
}
