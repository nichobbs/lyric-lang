//! wire2.l - the `bootstrap` of a wire lowered from TIR on dotnet (docs/70 phase 4c part 26, D1445): a binding that reads a binding declared
//! after it, an unannotated `val`, a `bind`, a `match` in an initialiser, two exposed bindings and an exposed `@provided` value (its accessor is not callable from source yet, so the store is unobservable).
package Wire2ViaTirMsil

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
  label: String
}

wire App {
  @provided config: Config
  singleton service: Service = Service(greeter = Greeter, label = label)
  singleton polite: Polite = Polite(who = config.name, tries = count)
  bind Greeter -> polite
  val count = config.retries + 1
  val label: String = match config.retries {
    case 0 -> "none"
    case _ -> "some"
  }
  expose service
  expose label
  expose config
}

func run(name: in String, retries: in Int): String {
  App.bootstrap(Config(name = name, retries = retries))
  val s = App.service()
  s.greeter.greet() + " " + s.label + " " + App.label()
}

func main(): Int {
  println(run("ann", 0))
  println(run("bob", 4))
  0
}
