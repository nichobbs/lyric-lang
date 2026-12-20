package App

func guarded(n: Int): Int {
  try {
    n + 1
  } catch e {
    -1
  } finally {
    match n {
      case 0 -> return 0
      case _ -> println("done")
    }
  }
}

func main(): Unit {
  println(guarded(1))
}
