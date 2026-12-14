//! protectedimpl.l - the members of `impl Iface for P` where `P` is a protected type, lowered from TIR on the JVM (docs/70 phase 4b part 22,
//! D1125): the contract elaborator moves each impl method into the type as a locked entry, so the member holds the instance lock, re-checks the
//! type's `invariant:` clauses on the way out, wakes the waiters of the type's `when:` barriers, and keeps its interface's `requires:`.
package ProtectedImplViaTir

import Std.Core
import Std.Console as Console

pub interface Counter {
  func bump(by: in Int): Int
    requires: by > 0
  func current(): Int
  func total(): Int
}

protected type Tally {
  var n: Int = 0
  var bumps: Int = 0
  invariant: n < 100
  entry waitFor(k: in Int): Int
    when: n >= k
  {
    n
  }
}

impl Counter for Tally {
  func bump(by: in Int): Int {
    n = n + by
    bumps = bumps + 1
    n
  }
  func current(): Int {
    self.n
  }
  func total(): Int {
    bumps
  }
}

async func waiter(t: in Tally): Int {
  t.waitFor(5)
}

func guarded(t: in Tally, by: in Int): String {
  try {
    toString(t.bump(by))
  } catch Bug as b {
    "bug"
  }
}

func main(): Unit {
  val t = Tally()
  val c: Counter = t
  Console.println(toString(c.bump(2)))
  Console.println(toString(c.current()))
  Console.println(guarded(t, 0))
  Console.println(toString(c.current()))
  Console.println(guarded(Tally(n = 98), 5))
  scope {
    val w = spawn waiter(t)
    Console.println(toString(c.bump(3)))
    Console.println(toString(await w))
  }
  Console.println(toString(c.total()))
}
