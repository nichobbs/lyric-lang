//! lambda_instances.l - a generic function whose lambda is lowered from TIR in one round of the instance fixpoint and whose
//! callee instance is dropped in the next (an or-pattern that binds a name stays on the AST path): the instance and the
//! closure class it made are both left out and the caller runs the AST copy (docs/70 phase 4c, D1104);
//! `msil-via-tir-e2e.sh` runs it both ways.
package LambdaInstancesViaTirMsil

func orBound[T](r: in Result[Int, Int], v: in T): Int {
  match r {
    case Ok(x) | Err(x) -> x
  }
}

func withLambda[T](r: in Result[Int, Int], v: in T): Int {
  val f = { n: Int -> n + 1 }
  f(orBound(r, v))
}

func plain[T](v: in T): Int {
  val f = { n: Int -> n * 2 }
  f(21)
}

func main(): Unit {
  println(withLambda(Ok(value = 1), "s"))
  println(plain("p"))
  println(plain(7))
}
