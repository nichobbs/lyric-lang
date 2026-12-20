//! mapviews.l - `mapKeys` and `mapValues` lowered from TIR on dotnet (docs/70 phase 4c, D1149): the instances `Tir.Mono` makes of the
//! standard library's snapshots iterate the host's key and value views (`dictGetKeys`, `dictGetValues`) with the `IEnumerable`
//! protocol of D1146.
package MapViewsViaTirMsil

import Std.Core
import Std.Collections

func keyCount(m: in Map[String, Int]): Int {
  mapKeys(m).count
}

func valueSum(m: in Map[String, Int]): Int {
  var total = 0
  for v in mapValues(m) {
    total = total + v
  }
  total
}

func joinedKeys(m: in Map[String, Int]): String {
  var acc = ""
  for k in mapKeys(m) {
    acc = acc + k + ";"
  }
  acc
}

func main(): Int {
  val m: Map[String, Int] = newMap()
  m.add("a", 1)
  m.add("b", 20)
  m.add("c", 300)
  println(keyCount(m))
  println(valueSum(m))
  println(joinedKeys(m))
  return 0
}
