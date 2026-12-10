//! externiter.l - `for` over a host class with no or several type parameters, or a raw one, from TIR on the JVM (docs/70 phase 4b part 15,
//! D1303): the loop is the `Iterator` protocol and the loop variable is the element type the checker walked from the class's
//! `Iterable` signature (`Object` for a raw `ArrayList`, `Path` for a `Path`).
package ExternIterViaTir

import Std.Core
import Std.Console as Console

extern type JArrayList = "java.util.ArrayList"

extern type JFile = "java.io.File"

extern type JPath = "java.nio.file.Path"

func joinList(): String {
  val a = JArrayList.new()
  val _ = a.add("x")
  val _2 = a.add("yz")
  var joined = ""
  for o in a {
    joined = joined + o.toString()
  }
  joined
}

func joinPath(): String {
  val p = JFile.new("a/b/c").toPath()
  var joined = ""
  for part in p {
    joined = joined + part.toString() + "/"
  }
  joined
}

func main(): Unit {
  Console.println(joinList())
  Console.println(joinPath())
}
