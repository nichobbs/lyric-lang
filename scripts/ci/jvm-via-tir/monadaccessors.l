//! monadaccessors.l - `.value` and `.error` of `Result` and `.value` of `Option` in a contract, from TIR on the JVM (docs/70 phase 4b
//! part 15, D1306): the field of the case class the receiver is, unerased to the node's type.
package Fixtures.MonadAccessorsViaTir

import Std.Core
import Std.Console as Console

func positive(n: in Int): Result[Int, String]
  ensures: result.isOk implies result.value >= 0
{
  if n < 0 {
    return Err("negative")
  }
  Ok(n)
}

func failing(n: in Int): Result[Int, String]
  ensures: result.isErr implies result.error.length > 0
{
  if n < 0 {
    return Err("negative")
  }
  Ok(n)
}

func maybe(n: in Int): Option[Int]
  ensures: result.isSome implies result.value == n
{
  if n < 0 {
    return None
  }
  Some(n)
}

func show(r: in Result[Int, String]): String {
  match r {
    case Ok(v) -> "ok " + toString(v)
    case Err(e) -> "err " + e
  }
}

func main(): Unit {
  Console.println(show(positive(3)))
  Console.println(show(positive(-3)))
  Console.println(show(failing(-1)))
  match maybe(7) {
    case Some(v) -> Console.println(toString(v))
    case None -> Console.println("none")
  }
}
