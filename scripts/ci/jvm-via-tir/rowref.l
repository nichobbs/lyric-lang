//! rowref.l - a row of an array of arrays passed by reference is the callee's own copy (docs/70 phase 4b part 13, D1262, D179): the
//! callee's row and the caller's array never share storage during the call, and the row is stored back when it returns.
package RowRefViaTirJvm

import Std.Core
import Std.Console

func peekRow(r: inout array[2, Int], m: inout array[2, array[2, Int]]): Int {
  r[0] = 7
  val seen = m[0][0]
  m[0][1] = 55
  seen * 100 + r[1]
}

func peekStrRow(r: inout array[2, String], m: inout array[2, array[2, String]]): String {
  r[0] = "R"
  val seen: String = m[0][0]
  m[0][1] = "M"
  seen + r[1]
}

func main(): Unit {
  var q: array[2, array[2, Int]] = [[0, 0], [0, 0]]
  println(toString(peekRow(q[0], q)))
  println(toString(q[0][0]))
  println(toString(q[0][1]))
  var s: array[2, array[2, String]] = [["a", "b"], ["c", "d"]]
  println(peekStrRow(s[0], s))
  println(s[0][0] + s[0][1])
}
