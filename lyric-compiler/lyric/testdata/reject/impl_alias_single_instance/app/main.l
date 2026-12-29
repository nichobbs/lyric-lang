package App

pub interface Show {
  func show(): String
}

pub record Box[T] {
  v: T
}

alias IntBox = Box[Int]

impl Show for IntBox {
  func show(): String = self.v.toString()
}

func main(): Unit {
}
