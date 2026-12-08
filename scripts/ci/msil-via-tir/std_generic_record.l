//! std_generic_record.l - a generic record of the standard library (`MapEntry[K, V]`, another assembly) is built, read and carried
//! through `mapEntries` from TIR (D1274): its closed instance is a TypeSpec over the assembly's TypeRef.
package StdGenericRecordViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

func entry(k: in String, v: in String): MapEntry[String, String] {
  MapEntry(key = k, value = v)
}

func joined(m: in Map[String, String]): String {
  val es = mapEntries(m)
  var out = ""
  for e in es {
    out = out + e.key + "=" + e.value + ";"
  }
  out
}

func main(): Unit {
  val e = entry("a", "b")
  Console.println(e.key + e.value)
  val m: Map[String, String] = newMap()
  m.add("x", "1")
  Console.println(joined(m))
}
