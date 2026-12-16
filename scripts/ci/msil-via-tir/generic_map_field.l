package GenericMapField

import Std.Core
import Std.Collections

protected type Registry[K, V] {
  var entries: Map[K, V]
  var log: List[K]
  entry store(k: in K, v: in V): Unit {
    entries[k] = v
    log.add(k)
  }
  func lookup(k: in K): Option[V] {
    mapGet(entries, k)
  }
  func size(): Int = entries.count
}

func main(): Int {
  val m: Map[String, Int] = newMap()
  val keys: List[String] = newList()
  val r: Registry[String, Int] = Registry(entries = m, log = keys)
  r.store("x", 10)
  r.store("y", 20)
  println(r.size())
  println(unwrapOr(r.lookup("x"), -1))
  println(r.lookup("z").isNone)
  0
}
