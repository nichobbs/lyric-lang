package App

func takeN[N: Nat](a: in array[N, Int]): Int = a[0]

// Checks with `N` symbolic, not at `N` = 2: the specialised body passes a
// length-2 array where the call gives the length 3 (#9172).
protected type V[N: Nat] {
  var items: array[N, Int]

  entry first(): Int {
    takeN[3](self.items)
  }
}

func main(): Int {
  val v: V[2] = V()
  v.first()
}
