//! finallyloops.l - loops wholly inside `finally` and `defer` bodies lowered from TIR on dotnet (docs/70 phase 4c,
//! D1080): `break` and `continue` there stay inside the handler and lower; `msil-via-tir-e2e.sh` runs it both ways.
package FinallyLoopsViaTirMsil

func cleanup(): Int {
  var total = 0
  try {
    total = 1
  } finally {
    var i = 0
    while i < 10 {
      i = i + 1
      if i == 2 {
        continue
      }
      if i == 5 {
        break
      }
      total = total + i
    }
  }
  total
}

func deferred(): Int {
  var seen = 0
  defer {
    var j = 0
    while true {
      j = j + 1
      if j > 3 {
        break
      }
      seen = seen + j
    }
    println(seen)
  }
  seen = 100
  seen
}

func main(): Unit {
  println(cleanup())
  println(deferred())
}
