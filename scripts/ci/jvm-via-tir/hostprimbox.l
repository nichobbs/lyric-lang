//! hostprimbox.l - a host method answering a primitive, whose extern type is the box class, lowered from TIR on the JVM (docs/70 phase 4b part 16,
//! D1324): `java.lang.Float.parseFloat` yields a `float` where the Lyric type is the `java.lang.Float` object, so the result is boxed.
@unsafe_ffi
package Fixtures.HostPrimBoxViaTir

import Std.Core
import Std.Console as Console

extern type JFloat = "java.lang.Float"
extern type JObject = "java.lang.Object"

func describe(o: in JObject): String = o.toString()

func parsed(): String {
  val o: JObject = externAsObject(JFloat.parseFloat("2.5"))
  describe(o)
}

func main(): Unit {
  Console.println("parsed=" + parsed())
}
