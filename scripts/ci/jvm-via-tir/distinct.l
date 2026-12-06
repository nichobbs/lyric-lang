//! distinct.l - named distinct and range types lowered from TIR on the JVM (docs/70 phase 4b, D1192): the wrapper class of
//! `Jvm.Lowering.lowerDistinctType` is the type of a local, a parameter and a result; `T.from(x)` is its static `from`,
//! `T.tryFrom(x)` its `tryFrom`, a conversion to the underlying type its `$value()`, and a value prints as its underlying
//! value.  An inline range parameter is checked on entry.
package DistinctViaTir

import Std.Core
import Std.Console as Console

type Age = Int range 0 ..= 150
type Small = Byte range 0 ..= 100
type Big = UInt range 0 ..= 4000000000
type Cents = Long
type Rate = Double range 0 ..= 1

func older(a: in Age): Age {
  Age.from(a.toInt() + 1)
}

func tiny(x: in Byte): Small {
  Small.from(x)
}

func big(x: in UInt): Big {
  Big.from(x)
}

func addCents(a: in Cents, b: in Cents): Cents {
  Cents.from(a.toLong() + b.toLong())
}

func rate(d: in Double): Rate {
  Rate.from(d)
}

func inl(x: in Int range 1 ..= 5): Int {
  x + 1
}

func describe(n: in Int): String {
  match Age.tryFrom(n) {
    case Ok(a) -> "ok " + toString(a)
    case Err(m) -> "err " + m
  }
}

func main(): Unit {
  Console.println(toString(older(Age.from(41))))
  Console.println(toString(tiny(7u8)))
  Console.println(toString(big(3000000000u32)))
  Console.println(toString(addCents(Cents.from(5), Cents.from(6))))
  Console.println(toString(rate(0.5)))
  Console.println(toString(inl(3)))
  Console.println(describe(42))
  Console.println(describe(200))
}
