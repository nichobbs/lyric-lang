//! patterns_misc.l - an or-pattern whose alternatives bind the same names, a float literal pattern and a `Unit` binding lower from
//! TIR (D1276).
package PatternsMiscViaTir

import Std.Core
import Std.Console as Console

union Shape {
  case Circle(r: Int)
  case Square(r: Int)
  case Dot
}

func size(s: in Shape): Int {
  match s {
    case Circle(n) | Square(n) -> n
    case Dot -> 0
  }
}

func band(x: in Double): String {
  match x {
    case 0.5 -> "half"
    case 1.0 -> "one"
    case _ -> "other"
  }
}

// A `Float` scrutinee compares against the literal rounded to binary32 (D155): `0.1` is not the double 0.1.
func fband(x: in Float): String {
  match x {
    case 0.1 -> "tenth"
    case 0.5 -> "half"
    case _ -> "other"
  }
}

func note(msg: in String): Unit {
  Console.println(msg)
}

func unitBinding(): Int {
  val u = note("noted")
  u
  7
}

func main(): Unit {
  Console.println(toString(size(Circle(r = 3))))
  Console.println(toString(size(Square(r = 4))))
  Console.println(toString(size(Dot)))
  Console.println(band(0.5))
  Console.println(band(1.0))
  Console.println(band(2.5))
  Console.println(fband(0.1))
  Console.println(fband(0.5))
  Console.println(fband(0.25))
  Console.println(toString(unitBinding()))
}
