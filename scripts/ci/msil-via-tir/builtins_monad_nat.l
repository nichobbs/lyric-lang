//! builtins_monad_nat.l - `Result.value`, `Result.error` and `Option.value`, `hashCode`, `Char.toFloat`, `Nat` (the conversions that make one,
//! operators, comparisons, `toString`) and `append` and `toList` of a slice of records, lowered from TIR on dotnet (docs/70 phase 4c part 18, D1355);
//! `msil-via-tir-e2e.sh` runs it both ways.
package BuiltinsMonadNatViaTirMsil

import Std.Core
import Std.Collections

record P {
  a: Int
  b: String
}

func appendInts(xs: in slice[Int]): slice[Int] {
  xs.append(7)
}

func appendRecs(xs: in slice[P]): slice[P] {
  xs.append(P(a = 1, b = "x"))
}

func listOfRecs(xs: in slice[P]): List[P] {
  xs.toList()
}

func resVal(r: in Result[Int, String]): Int {
  r.value
}

func resErr(r: in Result[Int, String]): String {
  r.error
}

func optVal(o: in Option[Int]): Int {
  o.value
}

func optStr(o: in Option[String]): String {
  o.value
}

func hashIt(s: in String): Int {
  hashCode(s)
}

func hashInt(i: in Int): Int {
  hashCode(i)
}

func natAdd(a: in Nat, b: in Nat): Nat {
  a + b
}

func natSub(a: in Nat, b: in Nat): Nat {
  a - b
}

func natLess(a: in Nat, b: in Nat): Bool {
  a < b
}

func natInt(n: in Nat): Int {
  n.toInt()
}

func natLong(n: in Nat): Long {
  n.toLong()
}

func intNat(i: in Int): Nat {
  i.toNat()
}

func longNat(i: in Long): Nat {
  i.toNat()
}

func doubleNat(d: in Double): Nat {
  d.toNat()
}

func charNat(c: in Char): Nat {
  c.toNat()
}

func charFloat(c: in Char): Float {
  c.toFloat()
}

type Count = Nat

func mkCount(n: in Long): Count {
  Count.from(n)
}

func tryNat(i: in Int): String {
  try {
    toString(i.toNat())
  } catch e {
    "negative"
  }
}

func main(): Int {
  println(toString(appendInts([1, 2]).length))
  val recs = appendRecs([P(a = 0, b = "w")])
  println(toString(recs.length) + "/" + recs[1].b)
  println(toString(listOfRecs(recs).count))
  println(toString(resVal(Ok(value = 5))))
  println(resErr(Err(error = "bad")))
  println(toString(optVal(Some(value = 9))))
  println(optStr(Some(value = "s")))
  println(toString(hashIt("abc") == hashIt("abc")))
  println(toString(hashInt(42)))
  println(toString(natAdd(intNat(3), intNat(4))))
  println(toString(natSub(intNat(1), intNat(2))))
  println(toString(natLess(intNat(3), intNat(4))))
  println(toString(natInt(longNat(12))))
  println(toString(natLong(doubleNat(7.9))))
  println(toString(charNat('A')))
  println(toString(charFloat('A')))
  println(tryNat(5))
  println(tryNat(0 - 5))
  println(toString(mkCount(8i64)))
  0
}
