package App

func fetch(): Option[Int] {
  Some(value = 1)
}

func guarded(n: Int): Option[Int] {
  try {
    Some(value = n)
  } finally {
    val m = fetch()?
    println(m)
  }
}

func main(): Unit {
  println("x")
}
