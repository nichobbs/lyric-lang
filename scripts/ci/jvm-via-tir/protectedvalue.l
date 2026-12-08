//! protectedvalue.l - a protected type over a value parameter is a class per value on the JVM (`Ring__V3`): its descriptors and the
//! calls of its members name that class (docs/70 phase 4b part 13, D1262).
package ProtectedValueViaTirJvm

import Std.Core
import Std.Console

protected type Ring[N: Nat] {
  var buf: array[N, Int]
  var next: Int = 0
  var filled: Int = 0
  entry push(v: in Int): Unit {
    buf[next] = v
    next = (next + 1) % N
    if filled < N {
      filled = filled + 1
    }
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

func newRing(): Ring[3] {
  Ring()
}

func fillRing(r: in Ring[3], n: in Int): Unit {
  var i = 0
  while i < n {
    r.push(i + 1)
    i = i + 1
  }
}

func main(): Unit {
  val r = newRing()
  fillRing(r, 5)
  println(toString(r.capacity()))
  println(toString(r.total()))
  val q: Ring[2] = Ring()
  q.push(10)
  println(toString(q.total() + q.capacity()))
}
