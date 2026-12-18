package LambdaAfterErasedMember

// A generic record whose members have type parameters of their own, with lambdas: a strict build drops them (D1485), and the lambdas of the item after the
// record keep the numbers the lift gave them, so the closure class that hosts a lambda reading the receiver is the one the lowering builds (#8284, D1489).
record Both[T] {
  v: T
  func both[U](self: in Both[T], u: in U): T {
    val f = { x: U -> v }
    f(u)
  }
  func mapTo[U](self: in Both[T], f: in (T) -> U): U {
    val g = { -> f(v) }
    g()
  }
  func twice(self: in Both[T]): T {
    val h = { -> v }
    h()
  }
}

func addTwo(n: in Int): Int {
  val k = { x: Int -> x + 2 }
  k(n)
}

func main(): Int {
  val b = Both(v = 5)
  println(toString(b.twice()))
  println(toString(addTwo(40)))
  0
}
