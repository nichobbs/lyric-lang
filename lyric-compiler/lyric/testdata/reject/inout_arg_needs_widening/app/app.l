package App

func bump(x: inout Long): Unit {
  x = x + 1
}

func main(): Int {
  var n: Int = 5
  bump(n)
  0
}
