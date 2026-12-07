//! generators.l - the `for` over the call of an async generator, lowered from TIR on the JVM (D1038, D1194): the call is the
//! generator's static factory, the loop is the `Iterator` protocol, and every way out of the loop (exhaustion, `break`, `return`,
//! a jump to an outer loop) closes the iterator, which unwinds a producer suspended at a `yield` so its `finally` block runs.
//! The generators themselves stay on the AST path (the producer class is `lowerAsyncGenerator`); `jvm-via-tir-e2e.sh` pins that.
package GeneratorsViaTir

import Std.Core
import Std.Console as Console

async func count(n: in Int): Int {
  var i = 0
  while i < n {
    yield i
    i = i + 1
  }
}

async func guarded(n: in Int): Int {
  try {
    var i = 0
    while i < n {
      yield i
      i = i + 1
    }
  } finally {
    Console.println("producer closed")
  }
}

func sumAll(n: in Int): Int {
  var s = 0
  for x in count(n) {
    s = s + x
  }
  s
}

func sumUntil(n: in Int, stop: in Int): Int {
  var s = 0
  for x in count(n) {
    if x == stop {
      break
    }
    s = s + x
  }
  s
}

func firstOver(n: in Int, limit: in Int): Int {
  for x in guarded(n) {
    if x > limit {
      return x
    }
  }
  -1
}

func main(): Unit {
  Console.println(toString(sumAll(5)))
  Console.println(toString(sumUntil(10, 4)))
  Console.println(toString(firstOver(10, 2)))
  Console.println(toString(firstOver(2, 5)))
}
