//! nevermatch.l - a value that never exists (`val s = Err(..)?`, a branch that returns) read at a type its use gives it, `CvFromNever`
//! (docs/70 phase 3c part 14, D1284): the operand ends the path and no value is made, so the join takes its stack shape from the other
//! arm. `msil-via-tir-e2e.sh` runs it both ways.
package NeverMatchViaTir

import Std.Core
import Std.Console as Console

func memberRead(fail: in Bool): Result[Int, String] {
  if fail {
    val s = Err(error = "stop")?
    return Ok(value = s.length)
  }
  Ok(value = 5)
}

func allErr(c: in Bool): Result[Int, String] {
  val s = (if c { Err(error = "then") } else { Err(error = "else") })?
  Ok(value = s.length)
}

func main(): Unit {
  match memberRead(true) {
    case Ok(v) -> Console.println(toString(v))
    case Err(e) -> Console.println(e)
  }
  match memberRead(false) {
    case Ok(v) -> Console.println(toString(v))
    case Err(e) -> Console.println(e)
  }
  match allErr(false) {
    case Ok(v) -> Console.println(toString(v))
    case Err(e) -> Console.println(e)
  }
}
