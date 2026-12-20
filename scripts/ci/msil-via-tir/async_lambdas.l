//! async_lambdas.l - lambdas in `async func`s lowered from TIR on dotnet (docs/70 phase 4c part 16, D1298): the closure
//! classes are the TIR lowering's own, so the AST lowering's lifted `__lambda_N` bodies of a function the TIR took are
//! stubs; `msil-via-tir-e2e.sh` runs it both ways.  Captures live across an `await` (in the state machine's fields), a
//! captured `var` written after an `await`, a nested lambda, a `Unit` lambda, a lambda that is passed on and one in an async generator.
package AsyncLambdasViaTirMsil

async func tick(n: Int): Int {
  n + 1
}

func apply(f: (Int) -> Int, x: Int): Int {
  f(x)
}

async func capturesParam(base: Int): Int {
  val add = { n: Int -> n + base }
  val a = await tick(3)
  add(a)
}

async func capturesVar(): Int {
  var total = 0
  val bump = { n: Int -> total = total + n }
  bump(5)
  val a = await tick(1)
  bump(a)
  total
}

async func nested(k: Int): Int {
  val outer = { n: Int -> val inner = { m: Int -> m * k }; inner(n) + 1 }
  val a = await tick(2)
  outer(a)
}

async func passed(scale: Int): Int {
  val a = await tick(4)
  apply({ n: Int -> n * scale }, a)
}

async func unitLambda(label: String): Unit {
  val say = { s: String -> println(label + s) }
  say("one")
  val a = await tick(0)
  say("two" + toString(a))
}

async func scaled(k: Int): Int {
  val times = { n: Int -> n * k }
  yield times(1)
  val a = await tick(1)
  yield times(a)
}

func main(): Int {
  println(toString(await capturesParam(10)))
  println(toString(await capturesVar()))
  println(toString(await nested(7)))
  println(toString(await passed(3)))
  await unitLambda("> ")
  for v in scaled(5) {
    println(toString(v))
  }
  0
}
