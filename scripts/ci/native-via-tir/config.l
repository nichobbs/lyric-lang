//! config.l - `config { }` fields lowered from TIR (docs/70 phase 4a): each field's reader is a function the
//! front end adds before the check, so the TIR builder builds its body and nothing is left on the AST path.
//! `native-via-tir-e2e.sh` runs it both ways.
package ConfigViaTir

import Std.Core
import Std.Console as Console

config Limits {
  port: Int range 1 ..= 65535 = 8080
  big: Long = 5000000000
  rate: Float = 0.5
  ratio: Double = 2.25
  on: Bool = true
  name: String = "svc"
  neg: Int = -3
}

func main(): Unit {
  Console.println(Limits.port.toString())
  Console.println(Limits.big.toString())
  Console.println(Limits.rate.toString())
  Console.println(Limits.ratio.toString())
  Console.println(Limits.on.toString())
  Console.println(Limits.name)
  Console.println(Limits.neg.toString())
}
