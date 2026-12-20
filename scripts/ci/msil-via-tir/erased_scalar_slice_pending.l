package ErasedScalarSlicePending

func make(n: in Int): slice[Int] {
  [n, n]
}

func plusLen(g: in (Int) -> slice[Int]): Int {
  1 + g(7).length
}

func main(): Int {
  println(toString(plusLen(make)))
  0
}
