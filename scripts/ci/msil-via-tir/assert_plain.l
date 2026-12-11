package AssertPlainFixture

func positive(x: in Int): Int {
  assert(x > 0)
  x
}

func named(x: in Int): Int {
  assert(x > 0, "x must be positive")
  x
}

func main(): Int {
  println(toString(positive(2)))
  println(toString(named(3)))
  println(toString(positive(-1)))
  0
}
