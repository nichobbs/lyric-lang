//! convs.l - the covariant and `Never`-function conversions, lowered from TIR on the JVM (docs/70 phase 4b, D1198): the JVM erases type
//! arguments, so a `Result[English, String]` used as a `Result[Greeter, String]` is the same value, and a function value that never
//! returns is one at any result type.
package Fixtures.ConvsViaTir

import Std.Core
import Std.Console as Console

interface Greeter {
  func greet(self: in Self): String
}

record English {
  n: Int
}

impl Greeter for English {
  func greet(self: in English): String = "hello " + toString(self.n)
}

func okEnglish(n: in Int): Result[English, String] = Ok(value = English(n = n))

func errEnglish(msg: in String): Result[English, String] = Err(error = msg)

func describe(r: in Result[Greeter, String]): String {
  match r {
    case Ok(g) -> g.greet()
    case Err(e) -> "err " + e
  }
}

func returned(n: in Int): Result[Greeter, String] {
  val r = okEnglish(n)
  return r
}

func stopped(): Never {
  panic("stopped")
}

func viaNever(): String {
  val f: () -> Int = stopped
  if false {
    return toString(f())
  }
  "not called"
}

func main(): Unit {
  Console.println(describe(returned(3)))
  Console.println(describe(okEnglish(4)))
  Console.println(describe(errEnglish("bad")))
  Console.println(viaNever())
}
