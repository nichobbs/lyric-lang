//! nevers.l - functions that return `Never`, lowered from TIR on the JVM (docs/70 phase 4b, D1114): the descriptor is the
//! `void` of a `Unit` result, and a caller's branch that calls one needs no value.
package Fixtures.NeversViaTir

import Std.Core
import Std.Console as Console

func fail(msg: in String): Never {
  panic(msg)
}

func pick(n: in Int): Int {
  if n > 0 {
    n * 2
  } else {
    fail("not positive")
  }
}

func guarded(n: in Int): String {
  if n < 0 {
    fail("negative")
  }
  "ok" + toString(n)
}

func main(): Int {
  Console.println(toString(pick(21)))
  Console.println(guarded(5))
  0
}
