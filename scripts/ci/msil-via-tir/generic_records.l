//! generic_records.l - generic records declared in the build, lowered from TIR on dotnet (docs/70 phase 4c part 11, D1206): the
//! closed instance as a parameter, result and local type, construction through the instance's constructor and a field read through a
//! TypeSpec-parented field reference, at `Int`, `String` and `UInt` (a scalar argument is the slot as it is).  `msil-via-tir-e2e.sh`
//! runs it both ways.
package GenericRecordsViaTirMsil

record Box[T] {
  value: T
}

record Pair[A, B] {
  first: A
  second: B
}

func make(n: in Int): Box[Int] {
  Box(value = n)
}

func unwrap(b: in Box[Int]): Int {
  b.value
}

func swap(p: in Pair[Int, String]): Pair[String, Int] {
  Pair(first = p.second, second = p.first)
}

func big(): Box[UInt] {
  Box(value = 3000000000u32)
}

func main(): Int {
  println(unwrap(make(4)))
  val s = swap(Pair(first = 1, second = "x"))
  println(s.first)
  println(s.second)
  println(big().value)
  0
}
