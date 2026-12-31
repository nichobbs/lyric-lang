package App

record Box[T] {
  v: T
}

alias B[T] = Box[T]

func f(c: in B[Int, String]): Unit = ()

func main(): Int = 0
