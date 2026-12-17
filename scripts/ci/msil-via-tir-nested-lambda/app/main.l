package NLApp

import Std.Console

// A lambda nested in a lambda inside a member of a generic record: the member is lowered from the typed IR, so the enclosing lambda's lifted
// body is dead, and the closure class the inner lambda would be hosted by is never built.
record Counter[T] {
  n: Int
  tag: T
  func nested(self: in Counter[T]): T {
    val outer = { -> val inner = { -> tag }; inner() }
    outer()
  }
  func deeper(self: in Counter[T]): Int {
    val a = { -> val b = { -> val c = { -> n + 1 }; c() }; b() }
    a()
  }
}

func main(): Int {
  val c: Counter[Int] = Counter(n = 4, tag = 5)
  println(toString(c.nested()))
  println(toString(c.deeper()))
  val s: Counter[String] = Counter(n = 1, tag = "five")
  println(s.nested())
  0
}
