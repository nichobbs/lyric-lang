package App

record Box[T] {
  v: T
}

alias B[T] = Box[T]

interface Holder[T] {
  func get(): T
}

impl[T] Holder[T] for B[T, T] {
  func get(): T = self.v
}

func main(): Int = 0
