//! lambda_edges.l - lambdas that `return`, sit in a `try`, are stored in a record field, are composed and capture `Double`s and
//! `Unit` closures lowered from TIR on dotnet (docs/70 phase 4c, D1104); `msil-via-tir-e2e.sh` runs it both ways.
package LambdaEdgesViaTirMsil

record Handler {
  name: String
  run: (Int) -> Int
}

func withReturn(): Int {
  val f = { n: Int ->
    if n > 3 {
      return n * 2
    }
    n
  }
  f(1) + f(5)
}

func inTry(k: in Int): Int {
  var res = 0
  try {
    val f = { n: Int -> n + k }
    res = f(10)
  } catch e {
    res = -1
  }
  res
}

func loopRet(): Int {
  val f = { xs: Int ->
    var i = 0
    var acc = 0
    while i < xs {
      acc = acc + i
      if acc > 10 {
        return acc
      }
      i = i + 1
    }
    acc
  }
  f(100) + f(3)
}

func handler(): Handler {
  val base = 5
  Handler(name = "h", run = { x: Int -> x + base })
}

func mk(s: in String): () -> String {
  val f = { -> s + "!" }
  f
}

func compose(f: (Int) -> Int, g: (Int) -> Int): (Int) -> Int {
  val h = { x: Int -> g(f(x)) }
  h
}

func unitCapture(): Unit {
  var count = 0
  val inc = { -> count = count + 1 }
  inc()
  inc()
  println(count)
  val show = { -> println(count) }
  show()
}

func doubles(): Double {
  var acc = 0.5
  val add = { d: Double -> acc = acc + d }
  add(1.5)
  add(2.0)
  acc
}

func main(): Unit {
  println(withReturn())
  println(inTry(1))
  println(loopRet())
  val h = handler()
  println(h.run(1))
  println(mk("a")())
  println(compose({ a: Int -> a + 1 }, { b: Int -> b * 2 })(3))
  unitCapture()
  println(doubles())
}
