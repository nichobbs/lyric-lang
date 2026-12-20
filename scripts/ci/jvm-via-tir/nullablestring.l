//! nullablestring.l - `+` with a `String?` operand, lowered from TIR on the JVM (docs/70 phase 4b part 18, D1339): an absent operand is the text
//! `null`, as on the AST path.
package Fixtures.NullableStringViaTir

import Std.Core
import Std.Console as Console

extern type JSys = "java.lang.System"

func show(): String {
  val p = JSys.getProperty("no.such.prop.zzz")
  val prev = JSys.setProperty("lyric.fixture.nullablestring", "x")
  val q = JSys.getProperty("lyric.fixture.nullablestring")
  "p=" + p + " q=" + q + " prev=" + prev
}

func main(): Unit {
  Console.println(show())
}
