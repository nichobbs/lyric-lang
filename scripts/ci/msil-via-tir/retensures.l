//! retensures.l - a trailing `if` or `match` whose every path `return`s, in a function with `ensures:` lowered from TIR on
//! dotnet (docs/70 phase 4c, D977): the contracts pass binds the trailing expression to the result local, which has no value to
//! store, and the lowering must not emit the store; `msil-via-tir-e2e.sh` runs it both ways.
package RetEnsuresViaTirMsil

import Std.Core

enum Color {
  case Red
  case Green
  case Blue
}

func sign(x: in Int): String
  ensures: result.length > 0
{
  if x >= 0 {
    return "non-negative"
  } else {
    return "negative"
  }
}

func name(c: in Color): String
  ensures: result.length > 0
{
  match c {
    case Red -> return "red"
    case Green -> return "green"
    case Blue -> return "blue"
  }
}

func main(): Unit {
  println(sign(3))
  println(sign(0 - 3))
  println(name(Color.Red))
  println(name(Color.Blue))
}
