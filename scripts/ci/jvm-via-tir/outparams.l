//! outparams.l - functions with `out` and `inout` parameters lowered from TIR on the JVM (docs/70 phase 4b, D982): the
//! parameter is a `Lyric$Ref$<K>` place reference, read through `get()` and written through `set(v)`.  The callers pass
//! the places, which the AST lowering still builds, so `jvm-via-tir-e2e.sh` requires the callee side to lower and the
//! callers' fallback to be the counted one.
package OutParamsViaTirJvm

import Std.Core
import Std.Console as Console

func bump(n: inout Int, by: in Int): Unit {
  n = n + by
}

func split(total: in Int, q: out Int, r: out Int): Unit {
  q = total / 10
  r = total % 10
}

func swapStrings(a: inout String, b: inout String): Unit {
  val t = a
  a = b
  b = t
}

func main(): Unit {
  var n = 5
  bump(n, 3)
  bump(n, 4)
  var q = 0
  var r = 0
  split(47, q, r)
  var a = "left"
  var b = "right"
  swapStrings(a, b)
  Console.println(toString(n))
  Console.println(toString(q * 100 + r))
  Console.println(a + "," + b)
}
