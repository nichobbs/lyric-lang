package App

record Tree {
  name: String
  kids: slice[Self]
}

func main(): Unit {
  println("x")
}
