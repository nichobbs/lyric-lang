package App

func three(): array[3, Int] = [1, 2, 3]

record V[N: Nat] {
  var items: array[N, Int]

  func reset(): Unit {
    self.items = three()
  }
}

func main(): Int {
  val v: V[2] = V()
  v.reset()
  0
}
