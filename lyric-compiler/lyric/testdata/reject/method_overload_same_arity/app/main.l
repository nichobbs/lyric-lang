package App

record Seed {
  n: Int

  func base(self: in Seed, x: in String): Int {
    self.n
  }

  func base(self: in Seed, x: in Int): Int {
    x
  }
}

func main(): Unit {
  println(toString(Seed(n = 1).base(5)))
}
