//! generators.l - async generators lowered from TIR on dotnet (docs/70 phase 4c, D1091): the MoveNext body of the generator
//! class comes from TIR, with `yield` in loops, branches, `try`/`finally` and after a `defer` (resumed through the region's own
//! dispatch), a `break` out of an endless loop, a blocking `await`, and a consumer that stops early so `DisposeAsync` runs the `finally` blocks.
//! `msil-via-tir-e2e.sh` runs it both ways; the consumers are plain functions whose `for` over a generator stays on the AST path.
package GeneratorsViaTirMsil

async func tick(n: Int): Int {
  n + 1
}

async func three(): Int {
  yield 1
  yield 2
  yield 3
}

async func upTo(n: Int): Int {
  var i = 1
  while i <= n {
    yield i
    i = i + 1
  }
}

async func evens(n: Int): Int {
  for i in 0 ..< n {
    if i % 2 == 0 {
      yield i * 10
    }
  }
}

async func words(): String {
  yield "a"
  yield "bb"
  yield "ccc"
}

async func guarded(): Int {
  try {
    yield 1
    yield 2
  } finally {
    println("guarded finally")
  }
  yield 3
}

async func deferred(): Int {
  defer {
    println("deferred ran")
  }
  yield 10
  yield 20
}

async func stops(n: Int): Int {
  var i = 0
  while true {
    if i >= n {
      break
    }
    yield i
    i = i + 1
  }
}

async func awaiting(): Int {
  val a = await tick(1)
  yield a
  val b = await tick(a)
  yield b
}

func main(): Unit {
  var s = 0
  for x in three() {
    s = s + x
  }
  println(s)
  for x in upTo(4) {
    println(x)
  }
  for x in evens(7) {
    println(x)
  }
  for w in words() {
    println(w)
  }
  for x in guarded() {
    println(x)
  }
  for x in deferred() {
    println(x)
  }
  for x in guarded() {
    println(x)
    break
  }
  for x in deferred() {
    println(x)
    break
  }
  for x in stops(2) {
    println(x)
  }
  for x in awaiting() {
    println(x)
  }
}
