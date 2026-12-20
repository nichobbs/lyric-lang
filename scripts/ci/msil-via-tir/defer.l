//! defer.l - `defer` lowered from TIR on dotnet (docs/70 phase 4c, D1079): LIFO order, early return, `break`,
//! exceptions, and `defer` with `try`; `msil-via-tir-e2e.sh` runs it both ways.
package DeferViaTirMsil

func ordered(): Unit {
  defer {
    println("first deferred")
  }
  defer {
    println("second deferred")
  }
  println("body")
}

func early(n: Int): Int {
  defer {
    println("cleanup")
  }
  if n > 0 {
    return 1
  }
  println("not early")
  2
}

func inLoop(): Int {
  var i = 0
  var total = 0
  while i < 5 {
    i = i + 1
    defer {
      total = total + 10
    }
    if i == 3 {
      break
    }
  }
  total + i
}

func boom(): Unit {
  defer {
    println("ran on panic")
  }
  panic("boom")
}

func deferAndTry(): String {
  defer {
    println("outer defer")
  }
  try {
    boom()
  } catch e {
    println("caught")
  }
  "done"
}

func main(): Unit {
  ordered()
  println(early(1))
  println(early(0))
  println(inLoop())
  println(deferAndTry())
}
