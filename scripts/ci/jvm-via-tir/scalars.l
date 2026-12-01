//! scalars.l - a program whose helper functions are all scalar, so `--via-tir` lowers them from
//! TIR on the JVM (docs/70 phase 4b, D930); `jvm-via-tir-e2e.sh` runs it both ways.
package ScalarsViaTirJvm

import Std.Core
import Std.Console as Console

func classify(x: in Int): Int {
  match x {
    case 1 -> 10
    case 2 -> 20
    case 3 -> 20
    case n if n > 100 -> n
    case _ -> 0
  }
}

func sumTo(n: in Int): Int {
  var acc = 0
  for i in 0 ..= n {
    acc += i
  }
  acc
}

func countUp(n: in Int): Int {
  var i = 0
  while i < n {
    i += 1
  }
  i
}

func skipOdd(n: in Int): Int {
  var acc = 0
  for i in 0 .. n {
    if i % 2 == 1 {
      continue
    }
    acc += i
  }
  acc
}

func quot(a: in Int, b: in Int): Int {
  a / b
}

func both(a: in Bool, b: in Bool): Bool {
  a and b
}

func widen(x: in Int): Long {
  val big: Long = x.toLong()
  big * 3000000000
}

func scale(x: in Double, k: in Double): Double {
  if x < 0.0 {
    return 0.0 - x * k
  }
  x * k + 0.5
}

func early(n: in Int): Int {
  if n > 10 {
    return n - 10
  }
  n
}

func fact(n: in Long): Long {
  if n <= 1 {
    1
  } else {
    n * fact(n - 1)
  }
}

func firstAbove(limit: in Int): Int {
  var i = 0
  while true {
    i += 7
    if i > limit {
      break
    }
  }
  i
}

func main(): Unit {
  Console.println(classify(1).toString())
  Console.println(classify(3).toString())
  Console.println(classify(500).toString())
  Console.println(classify(50).toString())
  Console.println(sumTo(4).toString())
  Console.println(countUp(7).toString())
  Console.println(skipOdd(10).toString())
  Console.println(quot(20, 4).toString())
  Console.println(both(true, false).toString())
  Console.println(widen(2).toString())
  Console.println(scale(-2.0, 3.0).toInt().toString())
  Console.println(scale(2.0, 3.0).toInt().toString())
  Console.println(fact(10).toString())
  Console.println(firstAbove(30).toString())
  Console.println(early(25).toString())
  Console.println(early(4).toString())
}
