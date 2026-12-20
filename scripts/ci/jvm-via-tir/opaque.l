//! opaque.l - an opaque type of another package (`Std.String.StringBuilder`) as a local, parameter and result of functions lowered from TIR
//! (docs/70 phase 4b, D992): the type is a reference to its class; calls go through the package's own functions.
package OpaqueViaTirJvm

import Std.Core
import Std.String
import Std.Console as Console

func fill(sb: in StringBuilder, n: in Int): Unit {
  var i = 0
  while i < n {
    sb.append("ab")
    i = i + 1
  }
}

func make(n: in Int): StringBuilder {
  val sb = StringBuilder.new()
  fill(sb, n)
  sb
}

func main(): Int {
  val sb = make(3)
  Console.println(sb.toString())
  0
}
