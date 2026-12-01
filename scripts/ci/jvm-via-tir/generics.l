//! generics.l - generic functions lowered from TIR on the JVM (docs/70 phase 4b, D947): `Tir.Mono` under the JVM policy
//! instantiates each generic function at the types its callers use, and the instances are lowered like any function.
package GenericsViaTirJvm

import Std.Core
import Std.Console as Console

func pick[T](a: in T, b: in T, first: in Bool): T {
  if first {
    a
  } else {
    b
  }
}

func same[T](x: in T): T {
  x
}

func addTwo(n: in Int): Int {
  same(n) + same(2)
}

func main(): Unit {
  Console.println(toString(pick(3, 4, true)))
  Console.println(toString(pick(3, 4, false)))
  Console.println(pick("a", "b", false))
  Console.println(toString(addTwo(5)))
  Console.println(same("done"))
}
