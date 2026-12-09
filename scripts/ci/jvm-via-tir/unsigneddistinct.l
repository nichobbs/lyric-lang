//! unsigneddistinct.l - distinct and range types over `UInt` and `ULong` (docs/70 phase 4b part 13, D1262): `from`, `tryFrom` and the
//! unwrap go through the wrapper class, whose own bounds compare unsigned, and `String + x` appends a distinct value as its underlying one.  A conversion to `Long` of a distinct `ULong` keeps the AST
//! path: the builder spells `h.toLong()` (the bit pattern) and `h.value.toLong()` (checked) alike.
package UnsignedDistinctViaTirJvm

import Std.Core
import Std.Console

type Population = UInt range 1000 ..= 4000000000

type BigId = ULong range 0 ..= 9000000000000000000

func describe(r: in Result[Population, String]): String {
  match r {
    case Ok(p) -> "ok " + toString(p.value.toLong())
    case Err(m) -> "err " + m
  }
}

func main(): Unit {
  println(describe(Population.tryFrom(3000000000u32)))
  println(describe(Population.tryFrom(5u32)))
  val p = Population.from(4000000000u32)
  println(toString(p.value.toLong()))
  val big = BigId.from(9000000000000000000u64)
  println(toString(big.value))
  println("pop " + p)
}
