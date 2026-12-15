//! wire3.l - a lambda in a wire binding initialiser that reads another binding, lowered from TIR on dotnet (docs/70 phase 4c part 26,
//! D1445): the lambda captures the binding's local of the `bootstrap`.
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
