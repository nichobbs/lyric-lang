//! asyncs_region.l - `try`/`catch`/`finally` and `defer` inside `async func`s lowered from TIR on dotnet (docs/70 phase 4c,
//! D1088).  V0012 forbids an `await` inside a `try` body, but an `await` after a `defer` sits inside the try region the
//! `defer` opens: resuming re-enters that region through its own dispatch, and the deferred block runs once, when the
//! function finishes, not when it suspends.  `msil-via-tir-e2e.sh` runs it both ways.
package AsyncsRegionViaTirMsil

async func tick(n: Int): Int {
  n + 1
}

async func boom(n: Int): Int {
  if n > 0 {
    panic("boom")
  }
  n
}

async func tryNoAwait(n: Int): Int {
  val a = await tick(n)
  var r = 0
  try {
    if a > 100 {
      panic("big")
    }
    r = a * 2
  } catch e {
    r = -1
  }
  val b = await tick(r)
  b
}

async func tryFinally(n: Int): Int {
  var log = 0
  try {
    log = log + 1
  } finally {
    println("finally ran")
  }
  val a = await tick(n)
  a + log
}

async func deferThenAwait(n: Int): Int {
  defer {
    println("deferred once")
  }
  val a = await tick(n)
  println("after first await")
  val b = await tick(a)
  a + b
}

async func twoDefers(n: Int): Int {
  defer {
    println("outer deferred")
  }
  val a = await tick(n)
  defer {
    println("inner deferred")
  }
  val b = await tick(a)
  a + b
}

async func deferEarlyReturn(n: Int): Int {
  defer {
    println("cleanup")
  }
  val a = await tick(n)
  if a > 3 {
    return a
  }
  val b = await tick(a)
  b
}

async func deferLoop(n: Int): Int {
  var total = 0
  var i = 0
  while i < n {
    i = i + 1
    defer {
      total = total + 100
    }
    val v = await tick(i)
    total = total + v
    if i == 2 {
      break
    }
  }
  total
}

async func catches(n: Int): Int {
  var r = 0
  try {
    r = 5
  } catch e {
    r = -1
  }
  val a = await tick(n)
  r + a
}

func main(): Unit {
  println(await tryNoAwait(1))
  println(await tryNoAwait(500))
  println(await tryFinally(1))
  println(await deferThenAwait(1))
  println(await twoDefers(1))
  println(await deferEarlyReturn(5))
  println(await deferEarlyReturn(1))
  println(await deferLoop(5))
  println(await catches(1))
}
