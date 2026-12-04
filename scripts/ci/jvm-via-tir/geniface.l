//! geniface.l - a call through a generic interface lowered from TIR on the JVM (docs/70 phase 4b, D1023): a value of `Source[Int]` is an `Object`, the
//! receiver is cast to the interface class and the erased result is unerased at the call.  `jvm-via-tir-e2e.sh` runs it both ways.
package GenIfaceViaTirJvm

import Std.Core
import Std.Console as Console

interface Source[T] {
  func next(self: in Self): T
}

record Counter {
  n: Int
}

impl Source[Int] for Counter {
  func next(self: in Counter): Int {
    self.n + 1
  }
}

record Namer {
  prefix: String
}

impl Source[String] for Namer {
  func next(self: in Namer): String {
    self.prefix + "!"
  }
}

func pull[T](s: in Source[T]): T {
  s.next()
}

func twice(s: in Source[Int]): Int {
  s.next() + s.next()
}

func main(): Int {
  val a: Source[Int] = Counter(n = 2)
  val b: Source[String] = Namer(prefix = "hi")
  Console.println(toString(pull(a)))
  Console.println(pull(b))
  Console.println(toString(twice(a)))
  0
}
