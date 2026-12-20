//! genericgen.l - instances of a generic async generator lowered from TIR on dotnet (docs/70 phase 4c part 26, D1452): the `MoveNext` of the AST copy the monomorphiser
//! makes for `each[Pt]` and `each[Option[Int]]` is lowered from the instance Tir.Mono made, so the element types are the checker's.  `msil-via-tir-e2e.sh` runs it both ways.
package GenericGenViaTir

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
    sum = sum + p.x * p.y
  }
  Console.println(toString(sum))
  val opts: List[Option[Int]] = newList()
  opts.add(Some(value = 5))
  opts.add(None)
  var n = 0
  for o in each(opts) {
    match o {
      case Some(v) -> {
        n = n + v
      }
      case None -> {
        n = n + 100
      }
    }
  }
  Console.println(toString(n))
}
