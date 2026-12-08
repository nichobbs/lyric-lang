//! genproducers.l - async generator producers lowered from TIR on the JVM (D1224): the body of the generator class's `run()` reads each
//! parameter from its field, coerces every `yield` to the element type, and closes through `finally` when the consumer stops early.
//! The generator class, its fields and its factory are the AST lowering's; only the body's instructions come from TIR.
package GenProducersViaTir

import Std.Core
import Std.Collections
import Std.Console as Console

async func words(prefix: in String, n: in Int): String {
  var i = 0
  while i < n {
    yield prefix + toString(i)
    i = i + 1
  }
}

async func pairsUpTo(n: in Int): (Int, Int) {
  var i = 0
  while i < n {
    var j = 0
    while j <= i {
      yield (i, j)
      j = j + 1
    }
    i = i + 1
  }
}

async func evens(limit: in Int): Int {
  var i = 0
  while i < limit {
    if i % 2 == 0 {
      yield i
    }
    i = i + 1
  }
}

async func closing(n: in Int): Int {
  try {
    var i = 0
    while i < n {
      yield i * 10
      i = i + 1
    }
  } finally {
    Console.println("closing done")
  }
}

async func scaled(k: in Int, items: in List[Int]): Int {
  val f = { x: Int -> x * k }
  for x in items {
    yield f(x)
  }
}

func main(): Unit {
  for w in words("w", 3) {
    Console.println(w)
  }
  var pairSum = 0
  for p in pairsUpTo(4) {
    val (a, b) = p
    pairSum = pairSum + a * 10 + b
  }
  Console.println(toString(pairSum))
  var evenSum = 0
  for e in evens(9) {
    evenSum = evenSum + e
  }
  Console.println(toString(evenSum))
  for c in closing(5) {
    if c >= 20 {
      break
    }
    Console.println(toString(c))
  }
  var scaledSum = 0
  val xs: List[Int] = [1, 2, 3]
  for s in scaled(7, xs) {
    scaledSum = scaledSum + s
  }
  Console.println(toString(scaledSum))
}
