//! hostiter.l - `for` over a host collection that is neither a `List` nor a slice, lowered from TIR on dotnet (docs/70 phase 4c, D1146):
//! the untyped `IEnumerable` protocol in a `try` that disposes the enumerator, with `break`, `continue` and an early `return`
//! out of the loop; `msil-via-tir-e2e.sh` runs it both ways.  The `@externTarget` stubs are the AST path's own and stay counted.
package HostIterViaTirMsil

import Std.Core

extern type Obj = "System.Object"

extern type Queue = "System.Collections.Queue"

@externTarget("System.Collections.Queue..ctor")
func newQueue(): Queue = ()

@externTarget("System.Collections.Queue.Enqueue")
@externInstance
func enqueue(q: in Queue, item: in String): Unit = ()

@externTarget("System.Convert.ToString")
func objectText(o: in Obj): String = ()

func lengths(q: in Queue): Int {
  var total = 0
  for o in q {
    val s: String = objectText(o)
    total = total + s.length
  }
  total
}

func lengthsUntilLong(q: in Queue): Int {
  var total = 0
  for o in q {
    val s: String = objectText(o)
    if s.length == 1 {
      continue
    }
    if s.length > 4 {
      break
    }
    total = total + s.length
  }
  total
}

func firstLong(q: in Queue): String {
  for o in q {
    val s: String = objectText(o)
    if s.length > 4 {
      return s
    }
  }
  "none"
}

func main(): Int {
  val q = newQueue()
  enqueue(q, "be")
  enqueue(q, "c")
  enqueue(q, "ab")
  enqueue(q, "alpha")
  enqueue(q, "zz")
  println(lengths(q))
  println(lengthsUntilLong(q))
  println(firstLong(q))
  val empty = newQueue()
  println(firstLong(empty))
  return 0
}
