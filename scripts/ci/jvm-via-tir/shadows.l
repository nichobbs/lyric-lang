//! shadows.l - the shapes of record methods and `impl` members the TIR lowering leaves to the AST lowering
//! (docs/70 phase 4b, D945, D946): a bare call that a sibling method shadows (#9577) and an interface call next to it, which
//! still lowers.  `jvm-via-tir-e2e.sh` builds it both ways and requires the same output and the
//! fallbacks it names.
package ShadowsViaTirJvm

import Std.Core
import Std.Console as Console

func probe(): Int {
  1
}

interface Named {
  func label(self: in Named): Int
}

record Holder {
  n: Int

  func probe(self: in Holder): Int {
    2
  }

  func viaBare(self: in Holder): Int {
    probe()
  }
}

impl Named for Holder {
  func label(self: in Holder): Int {
    self.n + 200
  }
}

func useNamed(x: in Named): Int {
  x.label()
}

func main(): Unit {
  val h = Holder(n = 5)
  Console.println(toString(h.viaBare()))
  Console.println(toString(probe()))
  Console.println(toString(useNamed(h)))
}
