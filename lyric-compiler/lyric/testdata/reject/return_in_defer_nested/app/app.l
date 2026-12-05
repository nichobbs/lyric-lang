package App

func cleanup(n: Int): Int {
  defer {
    if n > 0 {
      return n
    }
  }
  n + 1
}

func main(): Unit {
  println(cleanup(1))
}
