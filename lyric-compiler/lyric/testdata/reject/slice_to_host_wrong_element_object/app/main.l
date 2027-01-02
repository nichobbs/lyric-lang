package App

extern type ListT = "System.Collections.Generic.IEnumerable`1[System.Object]"

func main(): Unit {
  val numbers: slice[Int] = [1, 2, 3]
  val es: ListT = numbers
}
