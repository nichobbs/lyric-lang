//! distinctarith.l - operators on a distinct type lowered from TIR on the JVM (D1250): the wrapped values are computed on and a derived result
//! is wrapped again through the type's `from`, which checks its range; a method with an `inout` parameter is a call the lowering knows.
package DistinctArithViaTir

import Std.Core
import Std.Console as Console

type Cents = Int range 0 ..= 1000 derives Add, Sub, Compare

type Score = Long derives Add, Mul, Compare

record Wallet {
  var balance: Cents
}

func plus(a: in Cents, b: in Cents): Cents = a + b

func smaller(a: in Cents, b: in Cents): Bool = a < b

func topUp(w: inout Wallet, by: in Cents) {
  w.balance += by
}

func total(a: in Score, b: in Score): Score = a + b * a

record Acc {
  base: Int

  func addInto(self: in Acc, x: inout Int, v: in Int): Unit {
    x = x + self.base + v
  }
}

func main(): Unit {
  val a = Cents.from(300)
  val b = Cents.from(450)
  Console.println(toString(plus(a, b).value))
  Console.println(toString(smaller(a, b)))
  var w = Wallet(balance = a)
  topUp(w, b)
  Console.println(toString(w.balance.value))
  Console.println(toString(total(Score.from(3), Score.from(4)).value))
  var x = 1
  Acc(base = 10).addInto(x, 5)
  Console.println(toString(x))
}
