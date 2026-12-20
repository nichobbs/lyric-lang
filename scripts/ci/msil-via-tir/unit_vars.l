//! unit_vars.l - a `var` of type `Unit` lowered from TIR on dotnet (docs/70 phase 4c part 17, D1315): the builder declares one for a
//! `try` or `match` that yields `Unit`, which holds no value: the initializer runs for its effects, a read is nothing and an assignment
//! stores nothing.  `msil-via-tir-e2e.sh` runs it both ways.
package UnitVarsViaTirMsil

import Std.Core

func guarded(n: in Int): Int {
  var res = 0
  try {
    if n > 1 {
      panic("big")
    }
    res = n
  } catch Bug as b {
    res = 0 - 1
  }
  res
}

async func work(n: in Int): Int {
  var res = 0
  match n {
    case 0 -> {
      res = 10
    }
    case _ -> {
      try {
        res = n
      } catch Bug as b {
        res = 0 - 1
      }
    }
  }
  return res
}

func main(): Int {
  println(toString(guarded(1)))
  println(toString(guarded(5)))
  println(toString(await work(0)))
  println(toString(await work(3)))
  0
}
