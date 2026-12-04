//! contracts.l - `requires:` and `ensures:` clauses lowered from TIR on dotnet (docs/70 phase 4c, D977): the clauses
//! are asserts in the body, the postconditions run at every way out.  `msil-via-tir-e2e.sh` runs it both ways, and
//! builds a variant whose clause is violated to compare the panic message.
package ContractsViaTirMsil

import Std.Core
import Std.Console as Console

func half(n: in Int): Int
  requires: n >= 0
  ensures: result <= n
{
  n / 2
}

func clamp(n: in Int, lo: in Int, hi: in Int): Int
  requires: lo <= hi
  ensures: result >= lo and result <= hi
{
  if n < lo {
    return lo
  }
  if n > hi {
    return hi
  }
  n
}

func main(): Unit {
  Console.println(half(10).toString())
  Console.println(clamp(15, 0, 10).toString())
  Console.println(clamp(0 - 3, 0, 10).toString())
  Console.println(clamp(4, 0, 10).toString())
  Console.println(half(0 - 4).toString())
}
