//! wires3.l - the accessors of an exposed `@provided` member and of an exposed `bind`, called from TIR on the JVM (docs/70, D1447): `W.cfg()`
//! reads back the value given to `bootstrap`, `W.Greeter()` is the value bound to the interface `Greeter`.
package Fixtures.Wires3ViaTir

import Std.Core
import Std.Console as Console

record Config {
  retries: Int
}

interface Greeter {
  func greet(self: in Self): String
}

record Polite {
  tries: Int
}

impl Greeter for Polite {
  func greet(self: in Polite): String {
    "hello x" + toString(self.tries)
  }
}

wire W {
  @provided config: Config
  singleton polite: Polite = Polite(tries = config.retries + 1)
  bind Greeter -> polite
  expose config
  expose Greeter
}

func main(): Int {
  W.bootstrap(Config(retries = 4))
  Console.println(toString(W.config().retries))
  Console.println(W.Greeter().greet())
  0
}
