//! slicehostclass.l - a `slice` of a host class passed where the host class's array is wanted, lowered from TIR on the JVM (docs/70 phase 4b
//! part 18, D1340): the slice is an `Object[]`, copied into a `Callback[]` for the descriptor the `impl` of the extern interface has.
package Fixtures.SliceHostClassViaTir

import Std.Core
import Std.Console as Console

extern type JCallbackHandler = "javax.security.auth.callback.CallbackHandler"

extern type JCallback = "javax.security.auth.callback.Callback"

record Handler {
  tag: Int
}

impl JCallbackHandler for Handler {
  func handle(callbacks: in slice[JCallback]): Unit {
    ()
  }
}

func main(): Unit {
  val h = Handler(tag = 9)
  val cbs: slice[JCallback] = []
  h.handle(cbs)
  Console.println("tag=" + toString(h.tag))
}
