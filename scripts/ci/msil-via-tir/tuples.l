//! tuples.l - tuples, tuple patterns, destructuring `let`, union equality and map index reads lowered from TIR on dotnet
//! (docs/70 phase 4c, D1136): a tuple is the AST lowering's `LyricTuple` (a `List<object>` of boxed elements), so a tuple built
//! by one lowering is destructured by the other; `msil-via-tir-e2e.sh` runs it both ways.
package TuplesViaTirMsil

import Std.Core
import Std.Collections
import Std.Console as Console

union Color {
  case Red
  case Green
  case Custom(v: Int)
  case Named(name: String)
}

record Pt {
  x: Int
  y: Int
}

func pair(a: in Int, b: in String): (Int, String) {
  (a, b)
}

func swap(p: in (Int, String)): (String, Int) {
  val (a, b) = p;
  (b, a)
}

func sumPair(p: in (Int, Int)): Int {
  match p {
    case (x, y) -> x + y
  }
}

func nested(): Int {
  val (a, (b, c)) = (1, (2, 3))
  a * 100 + b * 10 + c
}

func firstOf(p: in (Pt, Long)): Int {
  val (pt, n) = p
  pt.x + n.toInt()
}

func atPoint(p: in Pt): Int {
  val Pt { x, y } = p
  x * 10 + y
}

func sameColor(a: in Color, b: in Color): Bool {
  a == b
}

func otherColor(a: in Color, b: in Color): Bool {
  a != b
}

func lookup(m: in Map[String, Int], k: in String): Int {
  m[k]
}

func main(): Int {
  val (n, s) = swapBack(swap(pair(7, "seven")))
  Console.println(toString(n) + s)
  Console.println(toString(sumPair((20, 22))))
  Console.println(toString(nested()))
  Console.println(toString(firstOf((Pt(x = 5, y = 6), 100))))
  Console.println(toString(sameColor(Custom(v = 3), Custom(v = 3))))
  Console.println(toString(sameColor(Custom(v = 3), Custom(v = 4))))
  Console.println(toString(sameColor(Red, Red)))
  Console.println(toString(otherColor(Red, Green)))
  Console.println(toString(atPoint(Pt(x = 4, y = 2))))
  Console.println(toString(sameColor(Named(name = "a"), Named(name = "a"))))
  Console.println(toString(sameColor(Named(name = "a"), Named(name = "b"))))
  val m: Map[String, Int] = newMap()
  m.add("a", 41)
  Console.println(toString(lookup(m, "a") + 1))
  return 0
}

func swapBack(p: in (String, Int)): (Int, String) {
  val (a, b) = p;
  (b, a)
}
