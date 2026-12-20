//! placeholders.l - a bare `default()` placeholder, a declared function used as a value and an `Option` of a function
//! (docs/70 phase 4a, D904). `var r: Point = default()` is the zero value of the type until a later assignment replaces it (null for
//! a reference, all zero bits for a by-value record), which releases nothing. A function named where a value is
//! expected is a closure of no captures that calls it. `native-via-tir-e2e.sh` requires every function from TIR,
//! the same output as the AST path, and a clean AddressSanitizer run.
package PlaceholdersViaTir

import Std.Core
import Std.Console as Console

ref record Counter {
  var n: Int
}

record Pair {
  a: Int
  b: Int
}

func twice(x: in Int): Int {
  x * 2
}

func shout(s: in String): String {
  s + "!"
}

func apply(f: in (Int) -> Int, x: in Int): Int {
  f(x)
}

func applyText(f: in (String) -> String, s: in String): String {
  f(s)
}

func pickFn(flag: in Bool): Option[(Int) -> Int] {
  if flag {
    Some(value = { x: Int -> x + 1 })
  } else {
    None
  }
}

func runFn(flag: in Bool, v: in Int): Int {
  match pickFn(flag) {
    case Some(g) -> g(v)
    case None -> v
  }
}

func pick(flag: in Bool): Int {
  var c: Counter = default()
  var s: String = default()
  var p: Pair = default()
  if flag {
    c = Counter(n = 7)
    s = "set"
    p = Pair(a = 1, b = 2)
  }
  if flag {
    c.n + s.length + p.a + p.b
  } else {
    p.a + p.b
  }
}

func main(): Unit {
  println(toString(pick(true)))
  println(toString(pick(false)))
  println(toString(apply(twice, 21)))
  println(applyText(shout, "hey"))
  val g = twice
  println(toString(g(5)))
  println(toString(runFn(true, 4)))
  println(toString(runFn(false, 4)))
}
