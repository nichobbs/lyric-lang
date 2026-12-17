//! The impls of a package other than the interface's: the clauses the interface carries are asserted
//! on their members, named over the member's own parameter names.
package IApp

import ILib
import Std.Core
import Std.Console as Console

record Doubler {
  n: Int
}

record Faulty {
  n: Int
}

impl Stepper for Doubler {
  func step(self: in Doubler, by: in Int): Int {
    by * 2
  }
}

impl Stepper for Faulty {
  func step(self: in Faulty, by: in Int): Int {
    by - 5
  }
}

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

func run(s: in Stepper, k: in Int): Int {
  s.step(k)
}

func main(): Int {
  CASE
}
