//! strict_refused.l - a function the typed-IR lowering refuses (`==` on arrays of host `Map`s has no element comparison): strict mode, which is
//! the default for every package (D1404), reports `I0004` naming the function and the construct; `LYRIC_MSIL_TIR_STRICT=0` keeps it on the AST path.
//! `msil-via-tir-e2e.sh` pins both.  Not a fixture of the output checks: the build is expected to fail.
package StrictRefusedViaTirMsil

import Std.Collections

func sameMaps(n: in Int): Int {
  val m: Map[String, Int] = newMap()
  val l: array[2, Map[String, Int]] = [m, m]
  val r: array[2, Map[String, Int]] = [m, m]
  if l == r {
    n
  } else {
    0
  }
}

func main(): Unit {
  println(sameMaps(3))
}
