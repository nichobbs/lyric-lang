//! genfieldset.l - `recv.field = value` on an instance of a generic record lowered from TIR on dotnet (docs/70 phase 4c part 15): the write goes
//! through the closed instance, in a generic function's instance and at a concrete type, through a `val` binding (a record with `var` fields is
//! mutable through it).  `msil-via-tir-e2e.sh` runs it both ways.
package GenFieldSetViaTirMsil

ref record Cell[T] {
  var value: T
  var count: Int
}

func overwrite[T](seed: in T, other: in T): T {
  val c = Cell(value = seed, count = 0)
  c.value = other
  c.value
}

func bump(c: in Cell[String]): Int {
  c.count = c.count + 1
  c.count
}

func main(): Int {
  println(overwrite(1, 2))
  println(overwrite("a", "b"))
  val c = Cell(value = "x", count = 4)
  println(bump(c))
  c.value = "y"
  println(c.value)
  return 0
}
