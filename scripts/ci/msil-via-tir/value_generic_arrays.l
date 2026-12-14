//! value_generic_arrays.l - a value-generic record's instances (`Ints[3]`, `Ints[2]` share the one CLR class, D173), `toSlice` of an
//! array of arrays and of records, and a compound assignment to an array element through a `Long` index lower from the typed IR
//! (docs/70 phase 4c part 22, #10045).
package ValueGenericArraysViaTirMsil

ref record Ints[N: Nat] {
  var data: array[N, Int]

  func sum(self: in Ints[N]): Int {
    var t = 0
    for x in self.data {
      t = t + x
    }
    t
  }
}

func total3(v: in Ints[3]): Int = v.sum()

func make2(): Ints[2] {
  val d: array[2, Int] = [5, 6]
  Ints(data = d)
}

func main(): Int {
  val d3: array[3, Int] = [1, 2, 3]
  val a = Ints(data = d3)
  println(total3(a))
  println(make2().sum())
  var g: array[2, array[2, Int]] = [[1, 2], [3, 4]]
  val s = g.toSlice()
  g[0][0] = 99
  println(s[0][0])
  var xs: array[3, Int] = [1, 2, 3]
  val i: Long = 1
  xs[i] += 40
  println(xs[1])
  0
}
