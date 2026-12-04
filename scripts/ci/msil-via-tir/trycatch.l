//! trycatch.l - try/catch/finally lowered from TIR on dotnet (docs/70 phase 4c, D1078): statement and value forms,
//! `return`, `break` and `continue` out of protected regions (`leave`), nested regions; `msil-via-tir-e2e.sh` runs it
//! both ways.
package TryCatchViaTirMsil

func risky(n: Int): Int {
  if n > 2 {
    panic("too big")
  }
  n * 10
}

func guarded(n: Int): Int {
  try {
    risky(n)
  } catch e {
    -1
  }
}

func stmtForm(n: Int): Unit {
  try {
    println(risky(n))
  } catch e {
    println("caught")
  }
  println("after")
}

func returnInBody(n: Int): Int {
  try {
    if n > 0 {
      return 100
    }
    println("no return")
  } finally {
    println("finally")
  }
  7
}

func returnInCatch(n: Int): String {
  try {
    risky(n)
  } catch e {
    return "from catch"
  }
  "from body"
}

func loops(): Int {
  var sum = 0
  var i = 0
  while i < 6 {
    i = i + 1
    try {
      if i == 2 {
        continue
      }
      if i == 5 {
        break
      }
      sum = sum + i
    } finally {
      sum = sum + 100
    }
  }
  sum
}

func nested(n: Int): Int {
  try {
    try {
      risky(n)
    } finally {
      println("inner finally")
    }
  } catch e {
    -2
  }
}

func rethrown(n: Int): Int {
  try {
    try {
      risky(n)
    } catch Exception as e {
      println("inner caught")
      throw e
    }
  } catch e2 {
    -3
  }
}

func main(): Unit {
  println(guarded(1))
  println(guarded(5))
  stmtForm(1)
  stmtForm(9)
  println(returnInBody(1))
  println(returnInBody(0))
  println(returnInCatch(1))
  println(returnInCatch(7))
  println(loops())
  println(nested(1))
  println(nested(8))
  println(rethrown(1))
  println(rethrown(6))
}
