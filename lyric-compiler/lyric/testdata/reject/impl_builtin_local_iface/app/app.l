package Builtin.App

interface Greeter {
  func greet(self: in Self): String
}

impl Greeter for String {
  func greet(self: in String): String = self
}

func hello[T](x: in T): String where T: Greeter = x.greet()

func main(): Int = 0
