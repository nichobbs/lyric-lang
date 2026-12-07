//! ifacecontracts.l - the clauses an `impl` member inherits from an interface of its own file, on the JVM (docs/70 phase 4b, D1032, D1159):
//! the member asserts the interface's `requires:` and `ensures:` over its own parameter names, lowered from TIR.
//! The last call violates the inherited `ensures:`; `jvm-via-tir-e2e.sh` requires the AST path's panic message.
package IfaceContractsViaTirJvm

import Std.Core
import Std.Console as Console

interface Halver {
  func half(self: in Self, a: in Int): Int
    requires: a >= 0
    ensures: result <= a
}

record Plain {
  k: Int
}

impl Halver for Plain {
  func half(self: in Self, x: in Int): Int {
    x / 2 + self.k - 1
  }
}

func through(h: in Halver, a: in Int): Int {
  h.half(a)
}

func main(): Unit {
  val p = Plain(k = 1)
  Console.println(toString(through(p, 10)))
  Console.println(toString(through(p, 6)))
  Console.println(toString(through(Plain(k = 20), 6)))
}
