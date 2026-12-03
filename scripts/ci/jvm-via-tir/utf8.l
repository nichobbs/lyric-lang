//! utf8.l - `stringToUtf8Bytes` lowered from TIR on the JVM (docs/70 phase 4b, D1024): the host `byte[]` is boxed into the
//! `Object[]` of `java.lang.Byte` a `slice[Byte]` is, and its elements read back as unsigned values.
package Fixtures.Utf8ViaTir

import Std.Core
import Std.Console as Console
import Std.Collections

func utf8Total(s: in String): Int {
  val b = stringToUtf8Bytes(s)
  var t = b.length * 1000
  for x in b {
    t = t + x.toInt()
  }
  t
}

func main(): Int {
  Console.println(toString(utf8Total("hé")))
  0
}
