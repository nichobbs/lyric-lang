package App

func guarded(n: Int): Int {
  try {
    n + 1
  } finally {
    return 0
  }
}

func main(): Unit {
  println(guarded(1))
}
