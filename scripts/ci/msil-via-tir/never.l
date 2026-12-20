//! never.l - a call of a function that never returns lowered from TIR on dotnet (docs/70 phase 4c, D1136): the path ends at the
//! call, so a function that ends in one needs no value after it; `msil-via-tir-e2e.sh` runs it both ways and compares the
//! panic.
package NeverViaTirMsil

import Std.Core
import Std.Console as Console

func stop(msg: in String): Never {
  panic(msg)
}

func pick(x: in Int): Int {
  if x > 0 {
    return x * 2
  }
  stop("non-positive")
}

func main(): Int {
  Console.println(toString(pick(21)))
  Console.println(toString(pick(0)))
  return 0
}
