//! xpkg.l - calls of functions of the bundled standard library lowered from TIR on dotnet (docs/70 phase 4c, D961);
//! `msil-via-tir-e2e.sh` runs it both ways.
package XpkgViaTirMsil

import Std.Path as Path
import Std.Math as Math

func joined(a: in String, b: in String): String {
  Path.join(a, b)
}

func biggest(a: in Int, b: in Int): Int {
  if a > b { a } else { b }
}

func main(): Unit {
  println(joined("a", "b"))
  println(biggest(3, 9))
  println(Math.absInt(0 - 4))
}
