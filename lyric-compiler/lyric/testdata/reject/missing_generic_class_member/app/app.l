package App

extern type Box[T] = "com.example.Box`1"

func size(b: in Box[Int]): Int = b.Count

func main(): Int = 0
