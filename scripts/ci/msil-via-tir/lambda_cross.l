//! lambda_cross.l - a function value made by one path is called by the other (docs/70 phase 4c, D1104): the functions that
//! match an or-pattern binding a name stay on the AST path and build or call lambdas, the others are lowered from TIR;
//! the delegates are the AST lowering's erased `Func`/`Action` on both sides; `msil-via-tir-e2e.sh` runs it both ways.
package LambdaCrossViaTirMsil

func bias(r: in Result[Int, Int]): Int {
  match r {
    case Ok(x) | Err(x) -> x + 1
  }
}

func astAdder(k: in Int): (Int) -> Int {
  val f = { x: Int -> x + k + bias(Ok(value = 0)) }
  f
}

func astCall(f: (Int) -> Int, n: in Int): Int {
  f(n) + bias(Err(error = 0))
}

func astNext(f: () -> Int): Int {
  f() + bias(Err(error = 0))
}

func astRun(f: () -> Unit): Unit {
  f()
  println(bias(Ok(value = 1)))
}

func tirMul(k: in Int): (Int) -> Int {
  val f = { x: Int -> x * k }
  f
}

func tirCall(f: (Int) -> Int, n: in Int): Int {
  f(n) + 1
}

func tirCounter(): () -> Int {
  var n = 0
  val f = { ->
    n = n + 1
    n
  }
  f
}

func main(): Unit {
  println(tirCall(astAdder(10), 5))
  println(astCall(tirMul(3), 4))
  astRun({ -> println("unit") })
  val c = tirCounter()
  println(astNext(c))
  println(c())
  val d = astAdder(100)
  println(d(1))
}
