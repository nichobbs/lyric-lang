package App

extern type Tup[A, B] = "System.Tuple`2"

func main(): Unit {
  val t = Tup.new(1, 2)
}
