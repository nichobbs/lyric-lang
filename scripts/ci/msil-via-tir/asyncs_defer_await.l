//! asyncs_defer_await.l - a `defer` whose block awaits, in an `async func` lowered from TIR on dotnet (docs/70 phase 4c, D1089,
//! #9502).  The deferred block cannot suspend inside a `finally` handler, so the lowering runs it after the region, outside
//! any protected region, and continues what the region was doing: the pending exception, a `return`, a `break` or a
//! `continue`.  The AST lowering refuses this program (T0120), so `msil-via-tir-e2e.sh` builds it via TIR only.
package AsyncsDeferAwaitViaTirMsil

async func tick(n: Int): Int {
  n + 1
}

async func note(s: String): Unit {
  println(s)
}

async func deferAwait(n: Int): Int {
  defer {
    val t = await tick(7)
    println("deferred await " + toString(t))
  }
  val m = await tick(n)
  if m > 0 {
    return m + 1
  }
  0
}

async func deferAwaitFall(n: Int): Int {
  defer {
    await note("fell off")
  }
  val m = await tick(n)
  m * 10
}

async func deferAwaitOrder(n: Int): Int {
  defer {
    await note("first declared")
  }
  defer {
    await note("second declared")
  }
  await tick(n)
}

async func deferAwaitLoop(n: Int): Int {
  var total = 0
  var i = 0
  while i < n {
    i = i + 1
    defer {
      total = total + await tick(0)
    }
    if i == 2 {
      continue
    }
    if i == 4 {
      break
    }
    total = total + 100
  }
  total
}

async func deferAwaitNested(n: Int): Int {
  defer {
    await note("outer")
  }
  var i = 0
  while i < n {
    i = i + 1
    defer {
      await note("inner " + toString(i))
    }
    if i == 2 {
      return i * 1000
    }
  }
  -1
}

async func deferAwaitPanics(n: Int): Int {
  defer {
    await note("cleanup after panic")
  }
  val a = await tick(n)
  if a > 0 {
    panic("boom")
  }
  a
}

func main(): Unit {
  println(await deferAwait(1))
  println(await deferAwait(-1))
  println(await deferAwaitFall(2))
  println(await deferAwaitOrder(3))
  println(await deferAwaitLoop(6))
  println(await deferAwaitNested(5))
  try {
    println(await deferAwaitPanics(1))
  } catch e {
    println("caught the panic")
  }
}
