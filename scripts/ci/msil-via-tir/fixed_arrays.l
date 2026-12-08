package FixedArrays

import Std.Collections

enum Mode {
  case Off
  case On
}

record Particle {
  var pos: array[3, Int]
  alive: Bool
}

func bump(n: inout Int): Unit {
  n = n + 10
}

func sumOf(a: in array[4, Int]): Int {
  var t = 0
  for x in a {
    t = t + x
  }
  t
}

func filled(): array[4, Int] {
  var a: array[4, Int]
  var i = 0
  while i < 4 {
    a[i] = i * i
    i = i + 1
  }
  a
}

func first(a: in array[2, Double]): Double {
  a[0]
}

func main(): Int {
  val a = filled()
  println(toString(a[3]))
  println(toString(a.length))
  println(toString(sumOf(a)))
  var b = a
  b[0] = 100
  println(toString(a[0]) + " " + toString(b[0]))
  val s = a.toSlice()
  println(toString(s.length))
  var modes: array[3, Mode]
  println(toString(modes[2] == Off))
  val p = Particle(alive = true)
  p.pos[1] = 7
  val q = p.copy(alive = false)
  p.pos[1] = 9
  println(toString(q.pos[1]) + " " + toString(p.pos[1]))
  bump(b[1])
  println(toString(b[1]))
  b[2] += 5
  println(toString(b[2]))
  val c: array[4, Int] = [0, 1, 4, 9]
  println(toString(a == c))
  println(toString(a != c))
  val k: Long = 3
  println(toString(a[k]))
  val d: array[2, Double] = [1.5, 2.5]
  println(toString(first(d)))
  var total = 0
  for x in a {
    total = total + x
  }
  println(toString(total))
  val nan = 0.0 / 0.0
  val n1: array[2, Double] = [nan, 1.0]
  val n2: array[2, Double] = [nan, 1.0]
  println(toString(n1 == n2))
  println(toString(a[4]))
  0
}
