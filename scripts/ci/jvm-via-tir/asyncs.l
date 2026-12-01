//! asyncs.l - `async func` and `await` on the JVM, where an async function is a synchronous method (docs/44), lowered
//! from TIR (docs/70 phase 4b, D942).  `jvm-via-tir-e2e.sh` runs it both ways.
package AsyncsViaTirJvm

import Std.Core
import Std.Console as Console

async func answer(): Int {
  42
}

async func greet(name: in String): String {
  "hello " + name
}

async func shout(name: in String): String {
  val g = greet(name)
  g + "!"
}

async func add(a: in Int, b: in Int): Int {
  a + b
}

async func total(): Int {
  val x = await add(1, 2)
  val y = await add(x, answer())
  x + y
}

async func main(): Unit {
  Console.println(answer().toString())
  Console.println(shout("ann"))
  Console.println(total().toString())
}
