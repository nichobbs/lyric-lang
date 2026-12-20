//! wire3.l - a lambda in a wire binding initialiser that reads another binding, lowered from TIR on dotnet (docs/70 phase 4c part 26,
//! D1445): `service` is built before `tag`, and its lambda captures the cell of `tag`'s local, so it sees "!" when it runs after `bootstrap`.
package Wire3ViaTirMsil

record Service {
  shout: (String) -> String
}

wire App {
  singleton service: Service = Service(shout = { s: String -> s + tag })
  val tag = "!"
  expose service
}

func main(): Int {
  App.bootstrap()
  println(App.service().shout("hey"))
  0
}
