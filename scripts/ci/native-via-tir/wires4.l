//! wires4.l - a wire's slots on native (D1469): `bootstrap` run three times replaces each binding, and a reference binding it replaces is
//! released (under AddressSanitizer the run fails on a leak or a double release); an exposed `val` of a scalar type reads back its zero before
//! `bootstrap`, and an exposed reference binding is a fresh owner of the value each accessor call returns.
package Fixtures.Wires4ViaTir

import Std.Core
import Std.Console as Console

record Config {
  name: String
  retries: Int
}

record Holder {
  label: String
  copies: slice[String]
}

wire W {
  @provided config: Config
  singleton holder: Holder = Holder(label = config.name + "!", copies = [config.name, config.name + "2"])
  val total: Int = config.retries * 2
  expose holder
  expose total
}

func main(): Int {
  Console.println(toString(W.total()))
  var i = 0
  while i < 3 {
    W.bootstrap(Config(name = "cfg" + toString(i), retries = i + 1))
    val h = W.holder()
    Console.println(h.label + " " + toString(h.copies.length) + " " + h.copies[1] + " " + toString(W.total()))
    i = i + 1
  }
  0
}
