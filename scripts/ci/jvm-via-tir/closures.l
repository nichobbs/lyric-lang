//! closures.l - lambdas and calls through function values lowered from TIR on the JVM (docs/70 phase 4b, D984): a class
//! implementing `Lyric$Lambda` whose `invoke(Object[])` unpacks the parameters, a capture by value as a field, a capture
//! by reference as the enclosing local's heap cell.
package ClosuresViaTirJvm

import Std.Core
import Std.Console as Console

func applyInt(f: in (Int) -> Int, x: in Int): Int {
  f(x)
}

func applyTwo(f: in (Int, Int) -> Int, a: in Int, b: in Int): Int {
  f(a, b)
}

func applyStr(f: in (String) -> String, s: in String): String {
  f(s)
}

func runUnit(f: in () -> Unit): Unit {
  f()
  f()
}

func addK(k: in Int): Int {
  val add = { x: Int -> x + k }
  applyInt(add, 5)
}

func counter(): Int {
  var n = 0
  // The arrowless spelling on purpose: `lyric fmt` accepts it and writes `{ -> n = n + 1 }` (#9622).
  val bump = { n = n + 1 }
  runUnit(bump)
  runUnit(bump)
  n
}

func shouting(prefix: in String): String {
  applyStr({ s: String -> prefix + s + "!" }, "hey")
}

func nested(a: in Int): Int {
  val outer = { x: Int -> applyInt({ y: Int -> x * y + a }, 3) }
  outer(4)
}

func branchy(a: in Int): Int {
  applyTwo({ x: Int, y: Int -> x - y }, 10, if a > 0 { a } else { 0 - a })
}

func main(): Unit {
  Console.println(toString(applyInt({ x: Int -> x + 1 }, 41)))
  Console.println(toString(applyTwo({ a: Int, b: Int -> a * b }, 6, 7)))
  Console.println(toString(addK(10)))
  Console.println(toString(counter()))
  Console.println(shouting("oh "))
  Console.println(toString(nested(100)))
  Console.println(toString(branchy(3)))
  Console.println(toString(branchy(0 - 4)))
}
