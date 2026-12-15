//! externinout.l - an `impl` member of a host interface with an `inout` parameter is refused with J014 (docs/70 phase 4b part 23, D1436): a
//! host method has no by-reference parameters.
package ExternInoutRejectViaTir

import Std.Core
import Std.Console as Console

extern type Counter = "fx.Counter"

record Tally {
  tag: Int
}

impl Counter for Tally {
  func bump(by: inout Int): Unit {
    by = by + 1
  }
}

func main(): Unit {
  Console.println("built")
}
