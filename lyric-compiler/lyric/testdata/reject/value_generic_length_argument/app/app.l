package App

func takeN[N: Nat](a: in array[N, Int]): Int = a[2]

// The record's method is checked with `N` symbolic, where `array[N, Int]` is
// not an array of length 3: it used to build and panic at run time (#10571).
record V[N: Nat] {
  var items: array[N, Int]

  func m(): Int = takeN[3](self.items)
}

func main(): Int {
  val v: V[2] = V()
  v.m()
}
