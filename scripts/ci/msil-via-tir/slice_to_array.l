//! slice_to_array.l - a slice's `.toArray()` is the identity and lowers from TIR (docs/70 phase 4c part 19).
//! `msil-via-tir-e2e.sh` runs it both ways and requires the same output.
package SliceToArrayViaTirMsil

func sum(xs: in slice[Int]): Int {
  var t = 0
  for x in xs.toArray() {
    t = t + x
  }
  t
}

func main(): Int {
  val a = [3, 4, 5]
  println(sum(a))
  println(a.toArray().length)
  println([7].toArray()[0])
  0
}
