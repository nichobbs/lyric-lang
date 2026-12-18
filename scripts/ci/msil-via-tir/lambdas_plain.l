//! lambdas_plain.l - lambdas in plain functions only (docs/70 phase 4c, D1515): the typed IR holds every body, so no AST body is lowered
//! and no `__lambda_N` method is lifted out of one; `msil-via-tir-e2e.sh` checks the assembly holds none.
package LambdasPlainViaTirMsil

func apply(f: (Int) -> Int, n: in Int): Int {
  f(n)
}

func adder(k: in Int): (Int) -> Int {
  val f = { x: Int -> x + k }
  f
}

func main(): Unit {
  val inc = adder(3)
  println(toString(apply(inc, 4)))
  println(toString(apply({ x: Int -> x * 2 }, 5)))
}
