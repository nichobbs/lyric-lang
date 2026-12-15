//! wires2.l - the binding initialisers of a wire lowered from TIR on the JVM (docs/70 phase 4b part 26, D1444): a binding that reads a
//! binding declared after it, an unannotated `val`, a `bind` (`bind Greeter -> polite` stores `polite` under the interface's name, which the
//! `Service` initialiser reads as `Greeter`), a lambda in `service` that reads `tag`, which is built after `service` (the lambda reads it when
//! it runs, after `bootstrap`, and sees "!"), and a `match` in an initialiser.
package Fixtures.Wires2ViaTir

import Std.Core
import Std.Console as Console

record Config {
  name: String
  retries: Int
}

interface Greeter {
  func greet(self: in Self): String
}

record Polite {
  who: String
  tries: Int
}

impl Greeter for Polite {
  func greet(self: in Polite): String {
    "hello " + self.who + " x" + toString(self.tries)
  }
}

record Service {
  greeter: Greeter
  shout: (String) -> String
  label: String
}

wire App {
  @provided config: Config
  singleton service: Service = Service(greeter = Greeter, shout = { s: String -> s + tag }, label = label)
  singleton polite: Polite = Polite(who = config.name, tries = count)
  bind Greeter -> polite
  val count = config.retries + 1
  val tag = "!"
  val label: String = match config.retries {
    case 0 -> "none"
    case _ -> "some"
  }
  expose service
}

func run(name: in String, retries: in Int): String {
  App.bootstrap(Config(name = name, retries = retries))
  val s = App.service()
  s.greeter.greet() + " " + s.shout("hey") + " " + s.label
}

func main(): Int {
  Console.println(run("ann", 0))
  Console.println(run("bob", 4))
  0
}
