//! returnmatch.l - `return match` whose every arm returns, lowered from TIR on the JVM (docs/70 phase 4b part 18, D1340): the `match` never
//! completes, so the `return` holds a value of type `Never` and has nothing to return itself.  This is the shape `@derive(Hash)` writes for a union.
package Fixtures.ReturnMatchViaTir

import Std.Core
import Std.Console as Console

@derive(Equals)
@derive(Hash)
union Shape {
  case Circle(r: Int)
  case Rect(w: Int, h: Int)
  case Empty
}

func pick(n: in Int): Int {
  return match n {
    case 0 -> { return 10 }
    case _ -> { return n * 2 }
  }
}

func main(): Unit {
  Console.println("same=" + toString(Circle(r = 3).hash() == Circle(r = 3).hash()))
  Console.println("differ=" + toString(Circle(r = 3).hash() != Rect(w = 3, h = 1).hash()))
  Console.println("pick=" + toString(pick(0)) + "," + toString(pick(4)))
}
