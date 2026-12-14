//! erased_inout_derived.l - an `inout Self` argument of an interface method (the slot erases `Self` to `object&`), an operator derived for a
//! record (`@derive(Add, Sub)`), and a compound assignment whose value awaits lower from TIR (docs/70 phase 4c part 23).
package ErasedInoutDerivedViaTirMsil

ref record Acc {
  var n: Int
}

ref record Holder {
  var a: Acc
}

interface Merger {
  func merge(self: in Self, other: inout Self): Int
}

impl Merger for Acc {
  func merge(self: in Self, other: inout Self): Int {
    other.n = other.n + self.n
    other.n
  }
}

@derive(Add, Sub)
record Pair2 {
  a: Int
  b: Int
}

func sum2[T](a: in T, b: in T): T
  where T: Add
{
  a + b
}

func accumulate[T](xs: in slice[T], start: in T): T
  where T: Add
{
  var total = start
  for x in xs {
    total += x
  }
  total
}

async func three(): Int {
  return 3
}

async func compound(): Int {
  var t = 10
  t += await three()
  t *= await three()
  t
}

func viaLocal(): Int {
  val x = Acc(n = 5)
  var y = Acc(n = 7)
  x.merge(y)
  y.n
}

func viaField(): Int {
  val x = Acc(n = 2)
  val h = Holder(a = Acc(n = 40))
  x.merge(h.a)
  h.a.n
}

func main(): Int {
  println(toString(viaLocal()))
  println(toString(viaField()))
  val s = sum2(Pair2(a = 1, b = 2), Pair2(a = 10, b = 20))
  println(toString(s.a) + " " + toString(s.b))
  val t = accumulate([Pair2(a = 1, b = 1), Pair2(a = 2, b = 3)], Pair2(a = 0, b = 0))
  println(toString(t.a) + " " + toString(t.b))
  println(toString(await compound()))
  0
}
