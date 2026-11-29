//! asynciface.l - a call of an `async` interface method (docs/70 phase 4a, D893): the vtable slot returns the task handle,
//! awaited at the call, from a synchronous function (a blocking join) and from a coroutine (a suspend point), with a
//! reference result, a scalar result and a `Unit` result.  `native-via-tir-e2e.sh` requires every function from TIR, the
//! same output as the AST path, and a clean AddressSanitizer run.
package AsyncIfaceViaTir

import Std.Core

interface Greeter {
  async func greet(self: in Self, name: in String): String
  async func count(self: in Self, n: in Int): Int
  async func note(self: in Self, tag: in String): Unit
}

record English {
  prefix: String
}

impl Greeter for English {
  async func greet(self: in English, name: in String): String = self.prefix + " " + name

  async func count(self: in English, n: in Int): Int = n + 1

  async func note(self: in English, tag: in String): Unit {
    println("note " + tag)
  }
}

func direct(g: in Greeter): String {
  g.greet("a")
}

async func viaTask(g: in Greeter): String {
  val s = g.greet("b")
  g.note("c")
  s + toString(g.count(41))
}

func main(): Int {
  val g: Greeter = English(prefix = "hi")
  println(direct(g))
  println(viaTask(g))
  0
}
