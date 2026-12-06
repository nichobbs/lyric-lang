//! coalesce.l - `a ?? b` over a nullable host string, lowered from TIR on dotnet (docs/70 phase 4c, D1150): a nullable reference is
//! the reference itself, so `??` is `dup; brtrue; pop; <b>`.
package CoalesceViaTirMsil

import Std.Core

extern type Env = "System.Environment"

func envOr(name: in String, fallback: in String): String {
  Env.GetEnvironmentVariable(name) ?? fallback
}

func main(): Int {
  println(envOr("LYRIC_MSIL_VIA_TIR_SURELY_UNSET", "none"))
  println(envOr("PATH", "none").length > 0)
  return 0
}
