//! neverbind.l - the `?` operator applied to a value that binds no payload, lowered from TIR on the JVM (docs/70 phase 4b, D1196):
//! `Err(..)?` or `None?` as a statement matches a `Result[Never, E]` or `Option[Never]`, whose `Ok` or `Some` field has no value, so the
//! pattern binding of type `Never` reads nothing, as a `Unit` binding does.
package Fixtures.NeverBindViaTir

import Std.Core
import Std.Console as Console

func errStatement(fail: in Bool): Result[Int, String] {
  if fail {
    Err(error = "stopped")?
  }
  Ok(value = 1)
}

func errDiscarded(fail: in Bool): Result[Int, String] {
  if fail {
    val _ = Err(error = "discarded")?
  }
  Ok(value = 2)
}

func noneStatement(fail: in Bool): Option[Int] {
  if fail {
    None?
  }
  Some(value = 3)
}

func errTupleElement(fail: in Bool): Result[Int, String] {
  if fail {
    val (unused, n) = (Err(error = "tuple")?, 1)
    return Ok(value = n)
  }
  Ok(value = 5)
}

func show(r: in Result[Int, String]): String {
  match r {
    case Ok(v) -> "ok " + v.toString()
    case Err(e) -> "err " + e
  }
}

func showOpt(o: in Option[Int]): String {
  match o {
    case Some(v) -> "some " + v.toString()
    case None -> "none"
  }
}

func main(): Unit {
  Console.println(show(errStatement(true)))
  Console.println(show(errStatement(false)))
  Console.println(show(errDiscarded(true)))
  Console.println(show(errDiscarded(false)))
  Console.println(show(errTupleElement(true)))
  Console.println(show(errTupleElement(false)))
  Console.println(showOpt(noneStatement(true)))
  Console.println(showOpt(noneStatement(false)))
}
