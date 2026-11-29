//! deferasync.l - `defer` inside a coroutine lowered from TIR (docs/70 phase 4a, D894): the deferred blocks run in reverse
//! order at the fall-off, at an early `return` and at a `break`, a block that calls an async function awaits it at each exit,
//! and a reference local is released after the blocks. `native-via-tir-e2e.sh` requires every function from TIR, the same
//! output as the AST path, and a clean AddressSanitizer run.
package DeferAsyncViaTir

import Std.Core

async func tick(tag: in String): Int {
  println("tick " + tag)
  1
}

async func fallOff(): Int {
  defer {
    println("d1")
  }
  defer {
    println("d2")
  }
  println("body")
  10
}

async func early(flag: in Bool): String {
  val s = "s" + "x"
  defer {
    println("early " + s)
  }
  if flag {
    return "flagged"
  }
  "plain"
}

async func awaiting(): Int {
  defer {
    val n = tick("deferred")
    println("after " + toString(n))
  }
  val m = tick("body")
  if m > 0 {
    return m + 1
  }
  0
}

async func looped(): Int {
  var i = 0
  var total = 0
  while i < 5 {
    defer {
      total = total + 1
    }
    if i == 2 {
      break
    }
    i = i + 1
  }
  total
}

async func unitFn(): Unit {
  defer {
    println("unit done")
  }
  println("unit body")
}

func main(): Int {
  println(toString(fallOff()))
  println(early(true))
  println(early(false))
  println(toString(awaiting()))
  println(toString(looped()))
  unitFn()
  0
}
