package App

func takeN[N: Nat](a: in array[N, Int]): Int = a[0]

// The explicit length `N + 1` has no value until `N` is known: at `N` = 2 the
// specialised body passes a length-2 array where the call gives 3 (#9172).
protected type V[N: Nat] {
  var items: array[N, Int]

  entry first(): Int {
    takeN[N + 1](self.items)
  }
}

func main(): Int {
  val v: V[2] = V()
  v.first()
}
