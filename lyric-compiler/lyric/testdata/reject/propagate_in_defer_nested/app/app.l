package App

func fetch(i: Int): Result[Int, String] {
  Ok(value = i)
}

func cleanup(n: Int): Result[Int, String] {
  defer {
    var i = 0
    while i < n {
      match i {
        case 0 -> println("first")
        case _ -> {
          val v = fetch(i)?
          println(v)
        }
      }
      i = i + 1
    }
  }
  Ok(value = n)
}

func main(): Unit {
  println("x")
}
