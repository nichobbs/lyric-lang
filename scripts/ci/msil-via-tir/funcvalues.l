//! funcvalues.l - function values passed, stored and called from TIR on dotnet (docs/70 phase 4c, D979): the erased
//! `Func`/`Action` delegates of the AST lowering (docs/52), each argument boxed and the result unboxed, a `Unit` function an
//! `Action`.  The lambdas themselves are built on the AST path (the functions that write them stay there);
//! `msil-via-tir-e2e.sh` runs it both ways.
package FuncValuesViaTirMsil

import Std.Core

func applyTwice(f: (Int) -> Int, n: in Int): Int {
  f(f(n))
}

func run(f: () -> Unit): Unit {
  f()
}

func test(f: (String, Int) -> Bool, s: in String, n: in Int): Bool {
  f(s, n)
}

func scale(f: (Double) -> Double, x: in Double): Double {
  f(x) + 1.0
}

func greet(f: (String) -> String, name: in String): String {
  f("hi " + name)
}

func both(f: (Int) -> Int, g: (Int) -> Int, n: in Int): Int {
  g(f(n))
}

func each(f: (Int) -> Unit, n: in Int): Unit {
  var i = 0
  while i < n {
    f(i)
    i = i + 1
  }
}

func pick(f: (Int) -> Int, g: (Int) -> Int, first: in Bool): (Int) -> Int {
  if first {
    f
  } else {
    g
  }
}

func main(): Unit {
  println(applyTwice({ k: Int -> k * 3 }, 2))
  run({ -> println("ran") })
  println(test({ s: String, n: Int -> s.length > n }, "abcd", 3))
  println(scale({ x: Double -> x * 2.5 }, 2.0))
  println(greet({ s: String -> s + "!" }, "bob"))
  println(both({ a: Int -> a + 1 }, { b: Int -> b * 10 }, 4))
  each({ i: Int -> println(i) }, 2)
  val chosen = pick({ a: Int -> a + 100 }, { b: Int -> b + 200 }, false)
  println(chosen(1))
}
