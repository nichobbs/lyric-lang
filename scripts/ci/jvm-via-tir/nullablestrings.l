//! nullablestrings.l - `==` and `!=` on two `String?` operands (a host call's string result) lower from TIR as `java.util.Objects.equals`
//! (D1328): an absent value equals itself and no present one, two present strings compare by value.
package NullableStringsViaTir

import Std.Core
import Std.Console as Console

extern type JSystem = "java.lang.System"

func same(a: in String, b: in String): Bool {
  JSystem.getProperty(a) == JSystem.getProperty(b)
}

func differ(a: in String, b: in String): Bool {
  JSystem.getProperty(a) != JSystem.getProperty(b)
}

func show(b: in Bool): String {
  if b { "yes" } else { "no" }
}

func main(): Unit {
  Console.println(show(same("java.version", "java.version")))
  Console.println(show(same("java.version", "java.vendor")))
  Console.println(show(same("no.such.property.a", "no.such.property.b")))
  Console.println(show(same("java.version", "no.such.property.a")))
  Console.println(show(differ("java.version", "java.version")))
  Console.println(show(differ("no.such.property.a", "java.version")))
}
