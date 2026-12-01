//! unions.l - unions lowered from TIR on the JVM (docs/70 phase 4b, D935): cases with and without payloads,
//! `match` with bindings, wildcards and guards, a generic union whose payload slot is erased.  `jvm-via-tir-e2e.sh`
//! runs it both ways.
package UnionsViaTirJvm

import Std.Core
import Std.Console as Console

union Shape {
  case Circle(r: Int)
  case Rect(w: Int, h: Int)
  case Named(label: String, inner: Int)
  case Empty
}

union Tagged[T] {
  case Payload(v: T)
  case Missing
}

func mk(kind: in Int): Shape {
  if kind == 0 {
    Circle(r = 2)
  } else if kind == 1 {
    Rect(w = 3, h = 4)
  } else if kind == 2 {
    Named(label = "n", inner = 9)
  } else {
    Empty
  }
}

func area(s: in Shape): Int {
  match s {
    case Circle(r) -> 3 * r * r
    case Rect(w, h) -> w * h
    case Named(_, i) -> i
    case Empty -> 0
  }
}

func describe(s: in Shape): String {
  match s {
    case Circle(_) -> "circle"
    case Rect(w, _) if w > 10 -> "wide"
    case Rect(_, _) -> "rect"
    case Named(label, _) -> label
    case Empty -> "empty"
  }
}

func wrap(n: in Int): Tagged[Int] {
  Payload(v = n)
}

func nothing(): Tagged[Int] {
  Missing
}

func valueOr(t: in Tagged[Int], d: in Int): Int {
  match t {
    case Payload(v) -> v
    case Missing -> d
  }
}

func label(t: in Tagged[String]): String {
  match t {
    case Payload(v) -> "has " + v
    case Missing -> "none"
  }
}

func main(): Unit {
  Console.println(area(mk(0)).toString())
  Console.println(area(mk(1)).toString())
  Console.println(area(mk(2)).toString())
  Console.println(area(mk(3)).toString())
  Console.println(describe(mk(0)))
  Console.println(describe(Rect(w = 11, h = 2)))
  Console.println(describe(mk(1)))
  Console.println(describe(mk(2)))
  Console.println(describe(mk(3)))
  Console.println(valueOr(wrap(5), 0).toString())
  Console.println(valueOr(nothing(), 7).toString())
  Console.println(label(Payload(v = "x")))
  Console.println(label(Missing))
}
