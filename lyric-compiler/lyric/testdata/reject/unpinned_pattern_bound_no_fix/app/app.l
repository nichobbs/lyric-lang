package App

import Std.Core

// `r`'s error type is fixed by no use: the `Err` arm binds nothing that flows
// into a typed position (#8250).  Binding it (`case Err(e) -> Err(error = e)`)
// fixes it to the result's `String`; this variant is T0224 at the construction.
func f(): Result[Bool, String] {
  val r = Ok(value = true)
  match r {
    case Ok(v) -> Ok(value = v)
    case Err(_) -> Err(error = "x")
  }
}

func main(): Unit {
  println(toString(f().isOk()))
}
