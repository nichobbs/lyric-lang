//! patterns.l - record patterns, destructuring `val` and `?` lowered from TIR on the JVM (docs/70 phase 4b, D937).
//! `jvm-via-tir-e2e.sh` runs it both ways.
package PatternsViaTirJvm

import Std.Core
import Std.Console as Console

record P {
  x: Int
  y: Int
}

record Tag {
  name: String
  n: Int
}

func pick(p: in P): Int {
  match p {
    case P { x = 0, y = b } -> b
    case P { x = a, y = 9 } -> a * 100
    case P { x = a, y = b } -> a + b
  }
}

func label(t: in Tag): String {
  match t {
    case Tag { name = "root", n } -> "R" + n.toString()
    case Tag { name, n = 0 } -> name + "!"
    case Tag { name, n } -> name + n.toString()
  }
}

func swapSum(p: in P): Int {
  val P { x, y } = p
  x * 10 + y
}

func half(n: in Int): Result[Int, String] {
  if n % 2 == 0 {
    Ok(value = n / 2)
  } else {
    Err(error = "odd")
  }
}

func quarter(n: in Int): Result[Int, String] {
  val h = half(n)?
  val q = half(h)?
  Ok(value = q)
}

func both(a: in Option[Int], b: in Option[Int]): Option[Int] {
  val x = a?
  val y = b?
  Some(value = x + y)
}

func show(r: in Result[Int, String]): String {
  match r {
    case Ok(v) -> "ok " + v.toString()
    case Err(e) -> "err " + e
  }
}

func total(o: in Option[Int]): Int {
  match o {
    case Some(v) -> v
    case None -> -1
  }
}

func main(): Unit {
  Console.println(pick(P(x = 0, y = 7)).toString())
  Console.println(pick(P(x = 3, y = 9)).toString())
  Console.println(pick(P(x = 2, y = 5)).toString())
  Console.println(label(Tag(name = "root", n = 4)))
  Console.println(label(Tag(name = "leaf", n = 0)))
  Console.println(label(Tag(name = "leaf", n = 2)))
  Console.println(swapSum(P(x = 4, y = 2)).toString())
  Console.println(show(quarter(12)))
  Console.println(show(quarter(6)))
  Console.println(show(quarter(5)))
  Console.println(total(both(Some(value = 2), Some(value = 3))).toString())
  Console.println(total(both(Some(value = 2), None)).toString())
}
