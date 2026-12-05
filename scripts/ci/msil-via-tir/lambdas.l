//! lambdas.l - lambda expressions and closures lowered from TIR on dotnet (docs/70 phase 4c, D1104): a closure class with
//! typed fields for the captured values, a heap cell for a captured `var` (fresh at each execution of its declaration),
//! the erased `Func`/`Action` delegates of the AST lowering (docs/52); `msil-via-tir-e2e.sh` runs it both ways.
package LambdasViaTirMsil

ref record Box {
  var n: Int
}

record Scaler {
  factor: Int

  func scaler(self: in Scaler): (Int) -> Int {
    val f = { x: Int -> x * self.factor }
    f
  }
}

func apply(f: (Int) -> Int, n: in Int): Int {
  f(n)
}

func runUnit(f: () -> Unit): Unit {
  f()
}

func each(f: (Int) -> Unit, n: in Int): Unit {
  var i = 0
  while i < n {
    f(i)
    i = i + 1
  }
}

func adder(k: in Int): (Int) -> Int {
  val f = { x: Int -> x + k }
  f
}

func makeCounter(): () -> Int {
  var n = 0
  val f = { ->
    n = n + 1
    n
  }
  f
}

func twoCounters(): Int {
  val a = makeCounter()
  val b = makeCounter()
  val a1 = a()
  val a2 = a()
  val b1 = b()
  a2 * 10 + b1 + a1 * 100
}

func nested(a: in Int): Int {
  val outer = { b: Int ->
    val inner = { c: Int -> a + b + c }
    inner(10)
  }
  outer(5)
}

func nestedVar(): Int {
  var total = 0
  val add = { n: Int ->
    val bump = { -> total = total + n }
    bump()
  }
  add(3)
  add(4)
  total
}

func perIteration(): Int {
  var sum = 0
  var i = 0
  while i < 3 {
    var captured = i * 10
    val bump = { ->
      captured = captured + 1
      captured
    }
    bump()
    sum = sum + bump()
    i = i + 1
  }
  sum
}

func onBox(b: in Box): Int {
  val add = { k: Int ->
    b.n = b.n + k
    b.n
  }
  add(2)
  add(5)
}

func mixed(): String {
  val greet = { s: String, n: Int, ok: Bool -> if ok { s + toString(n) } else { s } }
  val half = { d: Double -> d / 2.0 }
  greet("x", 3, true) + greet("y", 4, false) + toString(half(5.0))
}

func main(): Unit {
  println(apply({ k: Int -> k * 3 }, 2))
  runUnit({ -> println("ran") })
  each({ i: Int -> println(i) }, 2)
  println(adder(10)(5))
  println(twoCounters())
  println(nested(1))
  println(nestedVar())
  println(perIteration())
  println(onBox(Box(n = 1)))
  println(Scaler(factor = 4).scaler()(6))
  println(mixed())
}
