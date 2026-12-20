//! outparams.l - `out` and `inout` parameters and arguments lowered from TIR on dotnet (docs/70 phase 4c, D978): the
//! parameter is a managed pointer to the caller's place, read with `ldind` and written with `stind`; a local, a parameter
//! and a field of a record are passed by address (`ldloca`, `ldarga`, `ldflda`) and a by-reference parameter is passed on as
//! it is; `msil-via-tir-e2e.sh` runs it both ways.
package OutParamsViaTirMsil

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

ref record Counter {
  var hits: Int
  var label: String
}

func tick(h: inout Int, by: in Int): Unit {
  h = h + by
}

func rename(l: inout String): Unit {
  l = l + "!"
}

func viaField(c: in Counter): Unit {
  tick(c.hits, 2)
  tick(c.hits, 3)
  rename(c.label)
}

func passOn(n: inout Int): Unit {
  bump(n, 10)
  bump(n, 100)
}

func loopCells(): Int {
  var total = 0
  var i = 0
  while i < 3 {
    var step = i
    bump(step, 1)
    total = total + step
    i = i + 1
  }
  total
}

func main(): Unit {
  val ctr = Counter(hits = 1, label = "c")
  viaField(ctr)
  var m = 1
  passOn(m)
  Console.println(toString(ctr.hits) + ctr.label)
  Console.println(toString(m))
  Console.println(toString(loopCells()))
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
