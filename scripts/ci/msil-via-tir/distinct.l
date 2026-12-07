//! distinct.l - distinct and range subtypes lowered from TIR on dotnet (docs/70 phase 4c part 10): `T.from(x)` (the bounds
//! check of a range subtype throws there), the unwrap to the underlying value and `T.tryFrom(x)` returning a `Result`;
//! `msil-via-tir-e2e.sh` runs it both ways; the last call violates the range.
package DistinctViaTirMsil

type Age = Int range 0 ..= 150

type CustomerId = Long

func makeAge(n: in Int): Age {
  Age.from(n)
}

func ageValue(a: in Age): Int {
  a.toInt()
}

func tryAge(n: in Int): Result[Age, String] {
  Age.tryFrom(n)
}

func describe(r: in Result[Age, String]): String {
  match r {
    case Ok(a) -> "ok " + toString(a.toInt())
    case Err(e) -> "err " + e
  }
}

func nextId(c: in CustomerId): Long {
  c.toLong() + 1
}

func main(): Int {
  println(ageValue(makeAge(41)))
  println(describe(tryAge(7)))
  println(describe(tryAge(200)))
  println(nextId(CustomerId.from(9)))
  println(ageValue(makeAge(151)))
  0
}
