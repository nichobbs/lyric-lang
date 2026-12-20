//! generatorgeneric.l - an instance of a generic async generator, lowered from TIR on the JVM (docs/70 phase 4b part 21, D1397): `each[T]`
//! specialised at a record, at `Option[Int]` and at `Int` has no AST copy once the AST monomorphiser is skipped, so each instance's generator
//! class and its static factory are emitted from the typed IR, and a `for` loop over the call of the instance iterates the factory's `Iterable`.
package GeneratorGenericViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

record Pt {
  x: Int
  y: Int
}

async func each[T](xs: in List[T]): T {
  for x in xs {
    yield x
  }
}

func main(): Unit {
  val pts: List[Pt] = newList()
  pts.add(Pt(x = 1, y = 2))
  pts.add(Pt(x = 3, y = 4))
  var sum = 0
  for p in each(pts) {
    sum = sum + p.x * 10 + p.y
  }
  Console.println(toString(sum))
  val opts: List[Option[Int]] = newList()
  opts.add(Some(value = 5))
  opts.add(None)
  var present = 0
  for o in each(opts) {
    match o {
      case Some(v) -> {
        present = present + v
      }
      case None -> {
        present = present + 100
      }
    }
  }
  Console.println(toString(present))
  val ns: List[Int] = newList()
  ns.add(7)
  ns.add(8)
  var total = 0
  for n in each(ns) {
    total = total + n
  }
  Console.println(toString(total))
}
