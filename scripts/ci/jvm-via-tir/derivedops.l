//! derivedops.l - operators derived for a homogeneous numeric record (`@derive(Add, Sub)`), component-wise, on a value, through a
//! generic function bounded by `Add`, and as a compound assignment (docs/70 phase 4b part 13, D1262).
package DerivedOpsViaTirJvm

import Std.Core
import Std.Collections
import Std.Console

@derive(Add, Sub)
record Pair2 {
  a: Int
  b: Int
}

@derive(Add, Sub)
record Vec {
  x: Float
  y: Float
}

func sum2[T](a: in T, b: in T): T
  where T: Add
{
  a + b
}

func accumulate(xs: in List[Pair2]): Pair2 {
  var acc = Pair2(a = 0, b = 0)
  for x in xs {
    acc += x
  }
  acc
}

func main(): Unit {
  val p = Pair2(a = 1, b = 2) + Pair2(a = 10, b = 20)
  println(toString(p.a * 100 + p.b))
  val q = Pair2(a = 10, b = 20) - Pair2(a = 3, b = 4)
  println(toString(q.a * 100 + q.b))
  val v = sum2(Vec(x = 1.5f32, y = 2.5f32), Vec(x = 0.5f32, y = 0.5f32))
  println(toString(v.x + v.y))
  val xs: List[Pair2] = newList()
  xs.add(Pair2(a = 1, b = 1))
  xs.add(Pair2(a = 2, b = 3))
  val t = accumulate(xs)
  println(toString(t.a * 10 + t.b))
}
