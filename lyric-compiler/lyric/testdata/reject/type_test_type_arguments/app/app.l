package TypeTest.App

interface Greeter {
  func greet(): String
}

record Box[T] {
  v: T
}

impl[T] Greeter for Box[T] {
  func greet(): String = "box"
}

func show(g: in Greeter): String {
  match g {
    case b is Box[String] -> b.v
    case _ -> "other"
  }
}

func main(): Int = 0
