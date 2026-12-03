//! tuples.l - tuples, `implies` and `??` lowered from TIR on the JVM (docs/70 phase 4b, D1053): a tuple is the package's
//! `__LyricTuple` (an `ArrayList` of boxed elements, `Object` in descriptors), a tuple pattern reads an element back by
//! index, `a implies b` is `not a or b` and `a ?? b` is the value of `a` unless it is null.
package Fixtures.TuplesViaTir

import Std.Core
import Std.Console as Console

extern type JSystem = "java.lang.System"

func pair(a: in Int, b: in String): (Int, String) {
  (a, b)
}

func total(p: in (Int, Int)): Int {
  val (x, y) = p
  x + y
}

func describe(t: in (Int, String)): String {
  match t {
    case (0, s) -> "zero:" + s
    case (n, s) -> toString(n) + s
  }
}

func implies(a: in Bool, b: in Bool): Bool {
  a implies b
}

func orDefault(name: in String, d: in String): String {
  val s: String? = JSystem.getenv(name)
  s ?? d
}

func main(): Unit {
  Console.println(describe(pair(0, "a")))
  Console.println(describe(pair(7, "b")))
  Console.println(toString(total((20, 22))))
  Console.println(toString(implies(true, false)))
  Console.println(toString(implies(false, false)))
  Console.println(orDefault("LYRIC_NO_SUCH_VARIABLE_9F3A", "none"))
  Console.println(toString(orDefault("PATH", "none").length > 0))
}
