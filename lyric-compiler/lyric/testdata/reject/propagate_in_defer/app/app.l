package App

func fetch(): Result[Int, String] {
  Ok(value = 1)
}

func cleanup(): Result[Int, String] {
  defer {
    val n = fetch()?
    println(n)
  }
  Ok(value = 2)
}

func main(): Unit {
  println("x")
}
