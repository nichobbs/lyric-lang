//! ifacecontracts.l - the clauses an `impl` member inherits from its interface's method (docs/70 phase 3c, D1032):
//! the member asserts the interface's `requires:` and `ensures:` over its own parameter names, in front of its own.
//! Every function lowers from TIR and prints what the AST path prints; `native-via-tir-e2e.sh` also compiles a
//! violated inherited clause and compares the panic message.
package IfaceContractsViaTir

import Std.Core
import Std.Console as Console

interface Divider {
  func div(self: in Self, a: in Int, b: in Int): Int
    requires: b != 0
    ensures: result <= a
}

record Plain { k: Int }

impl Divider for Plain {
  func div(self: in Plain, x: in Int, y: in Int): Int
    requires: x >= 0
  {
    x / y
  }
}

func through(d: in Divider, a: in Int, b: in Int): Int {
  d.div(a, b)
}

func main(): Unit {
  val p = Plain(k = 1)
  println(toString(through(p, 10, 2)))
  println(toString(through(p, 9, 3)))
}
