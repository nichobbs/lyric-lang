//! wire.l - a wire's generated `bootstrap` and exposed accessors called from TIR on dotnet (docs/70 phase 4c part 11, D1204): the
//! factory builds the bindings from the provided values and an accessor returns an exposed binding; `msil-via-tir-e2e.sh` runs it
//! both ways.
package WireViaTirMsil

record Config {
  name: String
  retries: Int
}

wire App {
  @provided name: String
  singleton config: Config = Config(name = name, retries = 3)
  expose config
}

func describe(): String {
  val c = App.config()
  c.name + "/" + toString(c.retries)
}

func main(): Int {
  App.bootstrap("svc")
  println(describe())
  0
}
