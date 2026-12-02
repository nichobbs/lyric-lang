//! control.l - `try`/`catch`, `throw`, uninitialised `var`s and the line number table lowered from TIR on the JVM
//! (docs/70 phase 4b, D938).  `jvm-via-tir-e2e.sh` runs it both ways.
package ControlViaTirJvm

import Std.Core
import Std.Console as Console

func safeDiv(a: in Int, b: in Int): Int {
  var res: Int
  try {
    res = a / b
  } catch Exception {
    res = -1
  }
  res
}

func guarded(n: in Int): String {
  var result = "start"
  try {
    if n > 5 {
      panic("too big")
    }
    result = "fine"
  } catch Bug {
    result = "caught"
  }
  result
}

func nested(n: in Int): Int {
  var total = 0
  var i = 0
  while i < n {
    try {
      if i % 2 == 0 {
        panic("even")
      }
      total += 10
    } catch Exception {
      total += 1
    }
    i += 1
  }
  total
}

func reason(n: in Int): String {
  var res = ""
  try {
    if n > 0 {
      panic("boom " + n.toString())
    }
    res = "fine"
  } catch Bug as b {
    res = b.message
  }
  res
}

func firstAtLeast(x: in Int, v: in Int): Int {
  var i = x
  if i < v {
    while true {
      i = i + 1
      if i >= v {
        return i
      }
    }
  } else {
    return i
  }
}

func main(): Unit {
  Console.println(safeDiv(10, 2).toString())
  Console.println(safeDiv(1, 0).toString())
  Console.println(guarded(3))
  Console.println(guarded(9))
  Console.println(nested(5).toString())
  Console.println(reason(0))
  Console.println(reason(7))
  Console.println(firstAtLeast(0, 4).toString())
  Console.println(firstAtLeast(9, 4).toString())
}
