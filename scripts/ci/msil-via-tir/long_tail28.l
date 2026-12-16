package LongTail28

import Std.Core
import Std.Buffer

protected type Ring[N: Nat] {
  var buf: array[N, Int]
  var next: Int = 0
  entry push(v: in Int): Unit {
    buf[next] = v
    next = (next + 1) % N
  }
  func capacity(): Int = N
  func total(): Int {
    var t = 0
    for x in buf {
      t = t + x
    }
    t
  }
}

protected type Slots[T, N: Nat] {
  var items: array[N, T]
  var used: Int = 0
  entry put(v: in T): Unit {
    items[used] = v
    used = used + 1
  }
  func first(): T = items[0]
  func size(): Int = N
}

func newRing(): Ring[3] {
  val a: array[3, Int] = [0, 0, 0]
  Ring(buf = a)
}

record Vec {
  x: Int
  y: Int
}

ref record Box[T] {
  var items: array[2, T]
  tag: Int

  func m(self: in Box[T], s: in String): Int {
    3000 + s.length
  }

  func m(self: in Box[T], n: in Int, k: in Int = 2): Int {
    4000 + n * 10 + k
  }
}

func main(): Int {
  val r = newRing()
  r.push(4)
  r.push(5)
  r.push(6)
  r.push(7)
  println(r.capacity())
  println(r.total())
  val names: array[2, String] = ["", ""]
  val s = Slots(items = names)
  s.put("a")
  println(s.first() + toString(s.size()))
  val row: array[2, Int] = [0, 0]
  var rows = filled(2, row)
  rows[0][1] = 5
  var dup = rows
  dup[0][0] = 9
  println(rows[0][0])
  println(dup[0][0] + dup[0][1])
  val xs: array[2, buffer[Int]] = [filled(2, 1), filled(2, 2)]
  var ys = xs
  ys[0][0] = 7
  println(xs[0][0])
  println(ys[0][0])
  val va: array[2, Vec] = [Vec(x = 1, y = 2), Vec(x = 3, y = 4)]
  val vb: array[2, Vec] = [Vec(x = 1, y = 2), Vec(x = 3, y = 4)]
  val vc: array[2, Vec] = [Vec(x = 1, y = 2), Vec(x = 3, y = 5)]
  println(va == vb)
  println(va != vc)
  val inner: array[2, Int] = [1, 2]
  val other: array[2, Int] = [1, 3]
  val oa: array[2, Option[array[2, Int]]] = [Some(value = inner), None]
  val ob: array[2, Option[array[2, Int]]] = [Some(value = inner), None]
  val oc: array[2, Option[array[2, Int]]] = [Some(value = other), None]
  println(oa == ob)
  println(oa == oc)
  val b = Box(items = [10, 20], tag = 1)
  println(b.m(1))
  println(b.m("s"))
  var c = b.copy(tag = 2)
  c.items[0] = 99
  println(b.items[0])
  println(c.items[0])
  0
}
