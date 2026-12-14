//! slice_builtins.l - `.toSlice()` of a bracket literal, and `slice(start, end)` and `concat` of a slice whose elements are classes or functions (held as a
//! `List<object>` behind the slice type, D1133) and `==` of slices, lower from TIR (docs/70 phase 4c part 23, D1423).  The last call leaves the range and panics.
package SliceBuiltinsViaTirMsil

record P {
  x: Int
}

func literal(): Int {
  val s = [1, 2, 3].toSlice()
  val names = (["a", "b"]).toSlice()
  s[2] + s.length + names.length
}

func records(): Int {
  val ps: slice[P] = [P(x = 1), P(x = 2), P(x = 3), P(x = 4)]
  val mid = ps.slice(1, 3)
  mid.length * 100 + mid[0].x * 10 + mid[1].x
}

func functions(): Int {
  val fs: slice[(Int) -> Int] = [{ a: Int -> a + 1 }, { a: Int -> a * 3 }, { a: Int -> a - 2 }]
  val tail = fs.slice(1, 3)
  tail[0](5) + tail[1](5)
}

func concatEq(): Int {
  val fs: slice[(Int) -> Int] = [{ a: Int -> a + 1 }]
  val gs = fs.concat([{ a: Int -> a * 3 }])
  val a = [1, 2].toSlice()
  val b = a
  val same = a == b
  val diff = a != [1, 2].toSlice()
  gs[1](5) + (if same { 100 } else { 0 }) + (if diff { 1000 } else { 0 })
}

func outOfRange(): Int {
  val ps: slice[P] = [P(x = 1)]
  ps.slice(0, 2).length
}

func main(): Int {
  println(toString(literal()))
  println(toString(records()))
  println(toString(functions()))
  println(toString(concatEq()))
  println(toString(outOfRange()))
  0
}
