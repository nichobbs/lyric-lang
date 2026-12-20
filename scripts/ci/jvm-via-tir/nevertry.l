//! nevertry.l - a `match` whose arms all return, one of them through a `try` with a `catch` that returns, lowered from TIR on the
//! JVM (docs/70 phase 4b, D1117): the construct has type `Never`, so no value reaches the join after it.
package Fixtures.NeverTryViaTir

import Std.Core
import Std.Console as Console

record Bug2 {
  message: String
}

func parse(text: in String, field: in String, value: out String): Bool {
  value = text + field
  true
}

func fetch(): Result[String, String] {
  Ok(value = "t")
}

func jsonString(field: in String): Result[String, String] {
  match fetch() {
    case Err(e) -> return Err(error = e)
    case Ok(text) -> {
      try {
        var value: String = ""
        if parse(text, field, value) {
          return Ok(value = value)
        }
        return Err(error = "missing")
      } catch Bug as b {
        return Err(error = "bad " + b.message)
      }
    }
  }
}

func main(): Int {
  match jsonString("f") {
    case Ok(v) -> Console.println(v)
    case Err(e) -> Console.println(e)
  }
  0
}
