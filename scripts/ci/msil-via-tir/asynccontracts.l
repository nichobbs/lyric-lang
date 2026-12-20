//! asynccontracts.l - `requires:` and `ensures:` clauses on `async func`s, lowered from TIR on dotnet (docs/70 phase 4c, D1148): the
//! clauses are asserts in the state machine's body as for a plain function; the last call violates a precondition and both builds
//! panic with the same message.
package AsyncContractsViaTirMsil

import Std.Core
import Std.Console as Console

async func half(n: in Int): Int
  requires: n >= 0
  ensures: result <= n
{
  n / 2
}

async func clamp(n: in Int, lo: in Int, hi: in Int): Int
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

func main(): Int {
  Console.println(toString(await half(10)))
  Console.println(toString(await clamp(15, 0, 10)))
  Console.println(toString(await clamp(0 - 3, 0, 10)))
  Console.println(toString(await half(0 - 4)))
  return 0
}
