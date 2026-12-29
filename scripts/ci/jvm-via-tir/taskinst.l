//! taskinst.l - an instance of a generic function over a `Task[T]` handle is named `Task_<T>` as the former AST monomorphiser names it (docs/70 phase 4b
//! part 13, D1262).
package TaskInstViaTirJvm

import Std.Core
import Std.Console

async func triple(n: in Int): Int {
  return n * 3
}

func identityOver[T](x: in T): T {
  return x
}

async func throughGeneric(n: in Int): Int {
  scope {
    val t = identityOver(spawn triple(n))
    return await t
  }
}

func main(): Unit {
  println(toString(await throughGeneric(7)))
}
