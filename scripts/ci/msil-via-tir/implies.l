//! implies.l - `implies` in a postcondition lowered from TIR on dotnet (docs/70 phase 4c, D1139): `a implies b` is true when `a`
//! is false and `b` otherwise, short-circuiting; `msil-via-tir-e2e.sh` runs it both ways and compares the panic of the last call.
package ImpliesViaTirMsil

import Std.Core
import Std.Console as Console

func evenImpliesPositive(n: in Int): Int
  ensures: (n % 2 == 0) implies (result > 0)
{
  n
}

func main(): Unit {
  Console.println(evenImpliesPositive(4).toString())
  Console.println(evenImpliesPositive(0 - 3).toString())
  Console.println(evenImpliesPositive(0 - 4).toString())
}
