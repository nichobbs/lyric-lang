//! unitok.l - a `Unit` value in an erased slot lowered from TIR on the JVM (docs/70 phase 4b, D946): `Ok(())` stores
//! `null` where the AST lowering does, and a `match` that ignores the payload leaves nothing behind.
package UnitOkViaTirJvm

import Std.Core
import Std.Console as Console

func done(): Result[Unit, String] {
  return Ok(())
}

func failed(): Result[Unit, String] {
  Err(error = "bad")
}

func show(r: in Result[Unit, String]): String {
  match r {
    case Ok(_) -> "ok"
    case Err(e) -> e
  }
}

func doUnit(): Unit {
  ()
}

func afterUnitVal(): Int {
  val u = doUnit()
  val tail = 41
  tail + 1
}

func main(): Unit {
  Console.println(show(done()))
  Console.println(show(failed()))
  Console.println(toString(afterUnitVal()))
}
