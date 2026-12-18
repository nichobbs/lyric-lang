//! An `impl` of the restored dependency's interface asserts the clause the interface carries, named over its own parameter.
package RApp

import Std.Core
import Std.Console as Console
import RLib

record Plain {
  n: Int
}

impl Sink for Plain {
  func put(v: in Int): Int {
    v * 3
  }
}

func runSink(s: in Sink, k: in Int): Int {
  s.put(k)
}

func main(): Unit {
  Console.println(toString(runSink(Plain(n = 1), 2)))
  Console.println(toString(runSink(Plain(n = 1), 0)))
}
