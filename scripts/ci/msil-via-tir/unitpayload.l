//! unitpayload.l - a pattern that binds the `Unit` payload of a generic case (`Ok(u)` over a `Result[Unit, String]`), lowered from TIR
//! on dotnet (docs/70 phase 4c, D1161): the payload is the `object` the case stores, the binding is a `Unit` and carries no value.
package UnitPayloadViaTirMsil

import Std.Core

func step(ok: in Bool): Result[Unit, String] {
  if ok {
    Ok(())
  } else {
    Err("bad")
  }
}

func pass(ok: in Bool): Result[Unit, String] {
  match step(ok) {
    case Ok(u) -> Ok(u)
    case Err(e) -> Err(e + "!")
  }
}

func describe(r: in Result[Unit, String]): String {
  match r {
    case Ok(_) -> "ok"
    case Err(e) -> e
  }
}

func main(): Int {
  println(describe(pass(true)))
  println(describe(pass(false)))
  return 0
}
