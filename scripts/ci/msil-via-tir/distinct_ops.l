//! distinct_ops.l - operators on distinct and range subtypes lowered from TIR on dotnet (docs/70 phase 4c part 11, D1203): `==`,
//! derived arithmetic (re-wrapped through `from`, which re-checks a range), orderings, compound assignment to a local and to a
//! field, and `toString` and `println` of a distinct value; `msil-via-tir-e2e.sh` runs it both ways and the last call leaves the range.
package DistinctOpsViaTirMsil

import Std.Collections

type UserId = Long

type Cents = Long range 0 ..= 100000 derives Add, Sub, Mul, Compare

type Score = Int derives Add, Compare

type Ratio = Double derives Add, Compare

ref record Account {
  var balance: Cents
}

func sameUser(a: in UserId, b: in UserId): Bool {
  a == b
}

func total(a: in Cents, b: in Cents): Cents {
  a + b
}

func cheaper(a: in Cents, b: in Cents): Cents {
  if a < b { a } else { b }
}

func sumScores(xs: in List[Score]): Score {
  var acc = Score.from(0)
  for x in xs {
    acc += x
  }
  acc
}

func deposit(acct: in Account, amount: in Cents): Cents {
  acct.balance += amount
  acct.balance
}

func half(r: in Ratio): Ratio {
  r + r
}

func main(): Int {
  println(sameUser(UserId.from(7), UserId.from(7)))
  println(sameUser(UserId.from(7), UserId.from(8)))
  println(total(Cents.from(250), Cents.from(750)))
  println(cheaper(Cents.from(5), Cents.from(3)))
  val scores: List[Score] = newList()
  scores.add(Score.from(2))
  scores.add(Score.from(40))
  println(sumScores(scores))
  val acct = Account(balance = Cents.from(10))
  println(deposit(acct, Cents.from(90)))
  println(half(Ratio.from(1.25)))
  println("total=" + toString(total(Cents.from(1), Cents.from(2))))
  println(total(Cents.from(99999), Cents.from(5)))
  0
}
