//! text.l - string interpolation, matching a String against literals and `toString` of the scalars lowered
//! from TIR on the JVM (docs/70 phase 4b, D933); `jvm-via-tir-e2e.sh` runs it both ways.
package TextViaTirJvm

import Std.Core
import Std.Console as Console

func label(n: in Int, s: in String): String {
  "n=${n} s=${s}!"
}

func byName(s: in String): Int {
  match s {
    case "alpha" -> 1
    case "beta" -> 2
    case _ -> 0
  }
}

func flags(ok: in Bool, c: in Char, big: in Long): String {
  "ok=${ok} c=${c} big=${big}"
}

func order(a: in String, b: in String): Int {
  if a < b {
    -1
  } else if a == b {
    0
  } else {
    1
  }
}

func main(): Unit {
  Console.println(label(7, "q"))
  Console.println(byName("beta").toString())
  Console.println(byName("gamma").toString())
  Console.println(flags(true, 'x', 9000000000).toString())
  Console.println(order("a", "b").toString())
  Console.println(order("b", "b").toString())
  Console.println(order("c", "b").toString())
}
